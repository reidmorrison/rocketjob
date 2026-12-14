require "active_support/concern"

module RocketJob
  module Plugins
    module Job
      # The fields of every job, and the class-level declarations that the other plugins build on, such as `field`
      # with its `user_editable`, `class_attribute`, `copy_on_restart` and `path` options.
      module Model
        extend ActiveSupport::Concern

        included do
          # Fields that are end user editable.
          # For example are editable in Rocket Job Web Interface.
          class_attribute :user_editable_fields, instance_accessor: false
          self.user_editable_fields = []

          # Fields that hold a path or url, which can include credentials, see #display_attributes.
          class_attribute :path_fields, instance_accessor: false
          self.path_fields = []

          # Attributes to include when copying across the attributes to a new instance on restart.
          class_attribute :rocket_job_restart_attributes
          self.rocket_job_restart_attributes = []

          # Blocks to run in this job class once it includes RocketJob::Batch, see .rocket_job_batch_plugin.
          class_attribute :rocket_job_batch_plugins, instance_accessor: false
          self.rocket_job_batch_plugins = []

          #
          # User definable attributes
          #
          # The following attributes are set when the job is created

          # Description for this job instance
          field :description, type: String, class_attribute: true, user_editable: true, copy_on_restart: true

          # Priority of this job as it relates to other jobs [1..100]
          #   1: Highest Priority
          #  50: Default Priority
          # 100: Lowest Priority
          #
          # Example:
          #   A job with a priority of 40 will execute before a job with priority 50
          #
          # When a batch job is running and a higher priority job arrives, each of its workers moves to the higher
          # priority job after the slice that it is processing once `RocketJob::Config.re_check_seconds` have passed
          # since it started working on the batch job.
          field :priority, type: Integer, default: 50, class_attribute: true, user_editable: true, copy_on_restart: true
          validates_inclusion_of :priority, in: 1..100

          # When the job completes destroy it from both the database and the UI
          field :destroy_on_complete, type: Mongoid::Boolean, default: true, class_attribute: true, copy_on_restart: true

          # Run this job no earlier than this time
          field :run_at, type: Time, user_editable: true

          # If a job has not started by this time, destroy it
          field :expires_at, type: Time, copy_on_restart: true

          # Raise or lower the log level when calling the job
          # Can be used to reduce log noise, especially during high volume calls
          # For debugging a single job can be logged at a low level such as :trace
          #   Levels supported: :trace, :debug, :info, :warn, :error, :fatal
          field :log_level, type: Mongoid::StringifiedSymbol, class_attribute: true, user_editable: true, copy_on_restart: true
          validates_inclusion_of :log_level, in: SemanticLogger::LEVELS + [nil]

          #
          # Read-only attributes
          #

          # Current state, as set by the state machine. Do not modify this value directly.
          field :state, type: Mongoid::StringifiedSymbol, default: :queued

          # When the job was created
          field :created_at, type: Time, default: -> { Time.now }

          # When processing started on this job
          field :started_at, type: Time

          # When the job completed processing
          field :completed_at, type: Time

          # Number of times that this job has failed to process
          field :failure_count, type: Integer, default: 0

          # The name of the worker that is processing this job, while it is running. Cleared once it stops running,
          # such as when it completes, fails, is paused, aborted or requeued. The exception of a failed job keeps the
          # name of the worker that it failed on.
          field :worker_name, type: String

          #
          # Values that jobs can update during processing
          #

          # Allow a job to updates its estimated progress
          # Any integer from 0 to 100
          field :percent_complete, type: Integer, default: 0

          # Store the last exception for this job
          embeds_one :exception, class_name: "RocketJob::JobException"

          # Used when workers fetch jobs to work on.
          index({state: 1, priority: 1, _id: 1}, background: true)
          # Used by Mission Control to display completed jobs sorted by completion.
          index({completed_at: 1}, background: true)

          validates_presence_of :state, :failure_count, :created_at
        end

        module ClassMethods
          # Returns [String] the singular name for this job class
          #
          # Example:
          #   job = DataStudyJob.new
          #   job.underscore_name
          #   # => "data_study"
          def underscore_name
            @underscore_name ||= name.sub(/Job$/, "").underscore
          end

          # Allow the collective name for this job class to be overridden
          def underscore_name=(underscore_name)
            @underscore_name = underscore_name
          end

          # Returns [String] the human readable name for this job class
          #
          # Example:
          #   job = DataStudyJob.new
          #   job.human_name
          #   # => "Data Study"
          def human_name
            @human_name ||= name.sub(/Job$/, "").titleize
          end

          # Allow the human readable job name for this job class to be overridden
          def human_name=(human_name)
            @human_name = human_name
          end

          # Returns [String] the collective name for this job class
          #
          # Example:
          #   job = DataStudyJob.new
          #   job.collective_name
          #   # => "data_studies"
          def collective_name
            @collective_name ||= name.sub(/Job$/, "").pluralize.underscore
          end

          # Allow the collective name for this job class to be overridden
          def collective_name=(collective_name)
            @collective_name = collective_name
          end

          # Scope for jobs scheduled to run in the future
          def scheduled
            queued.where(:run_at.gt => Time.now)
          end

          # Scope for queued jobs that can run now
          # I.e. Queued jobs excluding scheduled jobs
          def queued_now
            queued.and(RocketJob::Job.where(run_at: nil).or(:run_at.lte => Time.now))
          end

          # Returns [Array<Hash>] how many jobs of each class are in each state, with one aggregation over the jobs:
          #   job_class: [String] the name of the class, as each job names it, see #rocket_job_class_name.
          #   state:     [Symbol] the state, or `:scheduled` for a job queued to run after `now`, see #scheduled?.
          #   count:     [Integer] how many jobs of the class are in the state.
          #   ready_at:  [Time|nil] for the jobs queued to run now, when the one that has waited the longest became
          #              ready to run, see #rocket_job_ready_at.
          def state_counts(now = Time.now)
            scheduled = {"$and" => [{"$eq" => ["$state", "queued"]}, {"$gt" => ["$run_at", now]}]}
            # #ready_at: nil, which $min ignores, for a job that started before, unless its run_at is after its start.
            ready_at  = {
              "$cond" => [
                {"$ifNull" => ["$started_at", false]},
                {"$cond" => [{"$gt" => ["$run_at", "$started_at"]}, "$run_at", nil]},
                {"$max" => ["$run_at", "$created_at"]}
              ]
            }
            pipeline = [
              {"$match" => criteria.selector},
              {
                "$group" => {
                  "_id"      => {
                    "job_class" => rocket_job_class_names_expression,
                    "state"     => {"$cond" => [scheduled, "scheduled", "$state"]}
                  },
                  "count"    => {"$sum" => 1},
                  "ready_at" => {"$min" => {"$cond" => [{"$eq" => ["$state", "queued"]}, ready_at, nil]}}
                }
              }
            ]
            collection.aggregate(pipeline).map do |group|
              state = group["_id"]["state"].to_sym
              {
                job_class: group["_id"]["job_class"] || name,
                state:     state,
                count:     group["count"],
                ready_at:  (group["ready_at"] if state == :queued)
              }
            end
          end

          # Returns [Hash|nil] the expression of an aggregation over the jobs of this class that gives the name of the
          # class that each one reports, see #rocket_job_class_name, or nil when that is the name of this class, which
          # its `_type` holds. A class whose jobs report another class, such as RocketJob::Jobs::ActiveJob, overrides
          # it, so that the job counts name the same class as the other metrics, see .state_counts.
          def rocket_job_class_name_expression
            nil
          end

          # Returns [String|Hash] the expression of an aggregation over the jobs of this class and its subclasses that
          # gives the name of the class that each one reports: its `_type`, or what the class of each loaded subclass
          # whose jobs report another class answers, see .rocket_job_class_name_expression.
          #
          # Nested `$cond`, rather than `$switch`, which AWS DocumentDB 3.6 and its elastic clusters do not support.
          def rocket_job_class_names_expression
            [self, *descendants].inject("$_type") do |otherwise, klass|
              expression = klass.rocket_job_class_name_expression
              next otherwise unless expression && klass.name

              {"$cond" => [{"$eq" => ["$_type", klass.name]}, expression, otherwise]}
            end
          end

          # Defines all the fields that are accessible on the Document
          # For each field that is defined, a getter and setter will be
          # added as an instance method to the Document.
          #
          # @example Define a field.
          #   field :score, :type => Integer, :default => 0
          #
          # @param [ Symbol ] name The name of the field.
          # @param [ Hash ] options The options to pass to the field, which are left unchanged.
          #
          # @option options [ Class ] :type The type of the field.
          # @option options [ String ] :label The label for the field.
          # @option options [ Object, Proc ] :default The field's default
          # @option options [ Boolean ] :class_attribute Keep the fields default in a class_attribute
          # @option options [ Boolean ] :user_editable Field can be edited by end users in RJMC
          # @option options [ Boolean ] :path Field holds a path or url, which is shown without its credentials,
          #   see #display_attributes. Always true for a field of type IOStreams::Path.
          #
          # @return [ Field ] The generated field
          def field(name, options = {})
            options = options.dup
            if (options.delete(:user_editable) == true) && !user_editable_fields.include?(name.to_sym)
              self.user_editable_fields += [name.to_sym]
            end

            path = (options.delete(:path) == true) || (options[:type] == IOStreams::Path)
            self.path_fields += [name.to_sym] if path && !path_fields.include?(name.to_sym)

            if options.delete(:class_attribute) == true
              class_attribute(name, instance_accessor: false)
              public_send("#{name}=", options[:default]) if options.key?(:default)
              # A Proc held by the class attribute, such as a lambda default, is evaluated in each job, as Mongoid
              # evaluates a Proc default.
              options[:default] = lambda do
                value = self.class.public_send(name)
                value.is_a?(Proc) ? instance_exec(&value) : value
              end
            end

            if (options.delete(:copy_on_restart) == true) && !rocket_job_restart_attributes.include?(name.to_sym)
              self.rocket_job_restart_attributes += [name.to_sym]
            end

            # Passes on the copy of the options, without those handled above.
            super
          end

          # Runs the supplied block in this job class once it includes RocketJob::Batch: now when it already has,
          # otherwise when it does, so that a plugin can act on the slices of a batch job, whichever of them the class
          # includes first.
          #
          # Example:
          #   included do
          #     rocket_job_batch_plugin { define_batch_throttle :my_throttle_exceeded? }
          #   end
          def rocket_job_batch_plugin(&block)
            return class_exec(&block) if include?(RocketJob::Batch)

            self.rocket_job_batch_plugins += [block]
          end

          # Builds this job instance from the supplied properties hash.
          # Overridden by batch to support child objects.
          def from_properties(properties)
            new(properties)
          end

          # Returns [Hash] the supplied properties of this job class that a Dirmon entry or an UploadFileJob saved
          # before Rocket Job v8, as v8 reads them, such as with a setting that v8 replaced. Unchanged, unless a
          # plugin converts its own properties: batch asks each of its categories, see
          # RocketJob::Category::Base#convert_saved_properties.
          def convert_saved_properties(properties)
            properties
          end

          # Returns [Array<String>] why the supplied properties cannot build this job, see `from_properties`, such as a
          # property that this job does not have. Empty when they can. Overridden by batch to also check its
          # categories.
          #
          # For example, the properties that a Dirmon entry or an UploadFileJob holds for this job class.
          def property_errors(properties)
            # Mongoid 9 returns Hash field keys as Strings, earlier versions as Symbols.
            properties.keys.filter_map do |key|
              next if public_method_defined?(:"#{key}=")

              "Unknown Property: Attempted to set a value for #{key.to_sym.inspect} which is not allowed on the job #{name}"
            end
          end

          # Returns [Hash] the supplied attributes or properties of this job class to show to people, with the value
          # of each field that holds a path or url shown by its display name, without any credentials,
          # see `path_fields`. Overridden by batch to also show the paths in its categories.
          #
          # For example, the properties that a Dirmon entry or an UploadFileJob holds for this job class.
          def display_properties(properties)
            properties.to_h do |key, value|
              [key, path_fields.include?(key.to_sym) ? RocketJob.path_display_name(value) : value]
            end
          end
        end

        # Returns [Float] the number of seconds the job has taken
        # - Elapsed seconds to process the job from when a worker first started working on it
        #   until now if still running, or until it was completed
        # - Seconds in the queue if queued
        def seconds
          if completed_at
            completed_at - (started_at || created_at)
          elsif started_at
            Time.now - started_at
          else
            Time.now - created_at
          end
        end

        # Returns a human readable duration the job has taken
        def duration
          RocketJob.seconds_as_duration(seconds)
        end

        # Returns [true|false] whether the job has expired
        def expired?
          expires_at && (expires_at < Time.now)
        end

        # Returns [true|false] whether the job is scheduled to run in the future
        def scheduled?
          queued? && run_at.present? && (run_at > Time.now)
        end

        # Return [true|false] whether this job is sleeping.
        # I.e. No workers currently working on this job even if it is running.
        def sleeping?
          running? && worker_count.zero?
        end

        # Returns [Integer] the number of workers currently working on this job.
        def worker_count
          running? && worker_name.present? ? 1 : 0
        end

        # Returns [Array<String>] names of workers currently working this job.
        def worker_names
          running? && worker_name.present? ? [worker_name] : []
        end

        # Clear `run_at` so that this job will run now.
        def run_now!
          update_attributes(run_at: nil) if run_at
        end

        # Returns [Time] at which this job was intended to run at.
        #
        # Takes into account any delays that could occur.
        # Recommended to use this Time instead of Time.now in the `#perform` since the job could run outside its
        # intended window. Especially if a failed job is only retried quite sometime later.
        def scheduled_at
          run_at || created_at
        end

        # Returns [Time|nil] when this job became ready to run, for how long it waited for a worker:
        # - A job that has not started: when it was created, or the time that it was scheduled to run at, if later.
        # - A job that started before, such as one that failed: the time that it was scheduled to run at, when that is
        #   after it last started, as the Retry plugin schedules each retry. Otherwise nil, such as for a job retried
        #   by hand, since when it became ready to run again is not kept.
        # A job requeued from a server that died is no longer started, so it is ready from when it first was, and so
        # is a batch job retried by hand after its before_batch callbacks failed, which starts afresh.
        #
        # last_started_at: [Time|nil] when this job last started, by default its `started_at`: before it starts again,
        #   see Plugins::Job::Instrumentation, which reads it as starting the job replaces it.
        #
        # Named after Rocket Job, as a job class may have a field or method named `ready_at` of its own.
        def rocket_job_ready_at(last_started_at = started_at)
          if last_started_at
            run_at if run_at && run_at > last_started_at
          else
            [run_at, created_at].compact.max
          end
        end

        # Returns [String] the name of the class whose code this job runs, which its metrics name, see
        # RocketJob::Metrics: the name of its own class, unless it runs the code of another, as
        # RocketJob::Jobs::ActiveJob runs that of an Active Job job. Named after Rocket Job, as a job class may have a
        # field or method named `class_name` of its own.
        def rocket_job_class_name
          self.class.name
        end

        # Returns [Hash] the attributes of this job to show to people, for example in Rocket Job Mission Control,
        # with each path or url shown by its display name, without any credentials, see `.display_properties`.
        def display_attributes
          self.class.display_properties(attributes)
        end

        # Returns [Hash] status of this job
        #
        # options: [Hash] the options of `serializable_hash`, such as `only:` or `methods:`, which `to_json` and
        #   Rails' `render json:` supply. The methods `seconds` and `duration` are always included.
        def as_json(options = nil)
          options = options ? options.dup : {}
          options[:methods] = Array(options[:methods]) | %i[seconds duration]
          attrs = serializable_hash(options)
          attrs.delete("failure_count") unless failure_count.positive?
          if queued?
            attrs.delete("started_at")
            attrs.delete("completed_at")
            attrs.delete("result")
            attrs
          elsif running?
            attrs.delete("completed_at")
            attrs.delete("result")
            attrs
          elsif completed?
            attrs.delete("percent_complete")
            attrs
          elsif paused?
            attrs.delete("completed_at")
            attrs.delete("result")
            # Ensure 'paused_at' appears first in the hash
            {"paused_at" => completed_at}.merge(attrs)
          elsif aborted?
            attrs.delete("completed_at")
            attrs.delete("result")
            {"aborted_at" => completed_at}.merge(attrs)
          elsif failed?
            attrs.delete("completed_at")
            attrs.delete("result")
            {"failed_at" => completed_at}.merge(attrs)
          else
            attrs
          end
        end

        # Returns [Hash] the status of this job
        def status(time_zone = "Eastern Time (US & Canada)")
          h = as_json
          h.delete("seconds")
          h.dup.each_pair do |k, v|
            case v
            when Time
              h[k] = v.in_time_zone(time_zone).to_s
            when BSON::ObjectId
              h[k] = v.to_s
            end
          end
          h
        end

        # Returns [true|false] whether the worker of this job runs on the named server, see RocketJob::Worker.on_server?.
        def worker_on_server?(server_name)
          RocketJob::Worker.on_server?(worker_name, server_name)
        end
      end
    end
  end
end

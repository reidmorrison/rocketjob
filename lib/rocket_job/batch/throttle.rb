require "active_support/concern"

module RocketJob
  module Batch
    # Rocket Job Batch Throttling Framework.
    #
    # Example:
    #   # Do not run any slices for this job when the MySQL slave delay exceeds 5 minutes.
    #   class MyJob < RocketJob::Job
    #     include RocketJob::Batch
    #
    #     # Define a custom mysql throttle
    #     # Prevents all slices from this job from running on the current server.
    #     define_batch_throttle :mysql_throttle_exceeded?
    #
    #     def perform(record)
    #       # ....
    #     end
    #
    #     private
    #
    #     # Returns true if the MySQL slave delay exceeds 5 minutes
    #     def mysql_throttle_exceeded?
    #       status        = ActiveRecord::Base.connection.connection.select_one('show slave status')
    #       seconds_delay = Hash(status)['Seconds_Behind_Master'].to_i
    #       seconds_delay >= 300
    #     end
    #   end
    module Throttle
      extend ActiveSupport::Concern

      included do
        class_attribute :rocket_job_batch_throttles
      end

      module ClassMethods
        # Add a new throttle.
        #
        # Parameters:
        #   method_name: [Symbol]
        #     Name of method to call to evaluate whether a throttle has been exceeded.
        #     Note: Must return true or false.
        #   filter: [Symbol|Proc]
        #     Name of method to call to return the filter when the throttle has been exceeded.
        #     Or, a block that will return the filter.
        #     Default: :throttle_filter_class (Throttle all jobs of this class)
        #     The filter is a Hash of MongoDB criteria that the worker that checked the throttle adds to the
        #     query that it finds jobs with, so every job that it works on must match them, until it checks
        #     again, every `RocketJob::Config.re_check_seconds`: such as `{:_type.nin => [self.class.name]}`,
        #     which leaves out every job of this class, see #throttle_filter_class.
        #     A filter of nil or false throttles nothing: the slice is processed, as though the throttle was
        #     not exceeded, and the throttles defined after it are not checked.
        #
        #   description: [String|Proc]
        #     Human readable reason why the job is throttled, persisted to `throttled_by`
        #     and shown in Mission Control. A Proc is called with the job and slice and
        #     must return a String. Default: a humanized version of the method name.
        #
        # Note: Throttles are executed in the order they are defined.
        def define_batch_throttle(method_name, filter: :throttle_filter_class, description: nil)
          # Duplicate to prevent modifying parent class throttles
          definitions = rocket_job_batch_throttles ? rocket_job_batch_throttles.dup : ThrottleDefinitions.new
          definitions.add(method_name, filter, description)
          self.rocket_job_batch_throttles = definitions
        end

        # Undefine a previously defined throttle
        def undefine_batch_throttle(method_name)
          return unless rocket_job_batch_throttles

          definitions = rocket_job_batch_throttles.dup
          definitions.remove(method_name)
          self.rocket_job_batch_throttles = definitions
        end

        # Has a throttle been defined?
        def batch_throttle?(method_name)
          rocket_job_batch_throttles.exist?(method_name)
        end
      end
    end
  end
end

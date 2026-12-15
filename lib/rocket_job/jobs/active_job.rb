module RocketJob
  module Jobs
    # Used to wrap an Active Job
    class ActiveJob < RocketJob::Job # :nodoc:
      field :data, type: Hash
      field :active_job_id, type: String
      field :active_job_class, type: String
      field :active_job_queue, type: String

      # Returns [Hash] an aggregation expression that gives the class of the Active Job job of each job, see
      # .rocket_job_class_name_expression of a job class: its `active_job_class`, or this class for a job without one.
      def self.rocket_job_class_name_expression
        {"$ifNull" => ["$active_job_class", "$_type"]}
      end

      # Runs the Active Job job with the id of this job as its `provider_job_id`, as the adapter gave it once it was
      # queued, see ActiveJob::QueueAdapters::RocketJobAdapter, since the adapter serialized its data before this job
      # had an id.
      def perform
        ::ActiveJob::Base.execute(data.merge("provider_job_id" => id.to_s))
      end

      # Returns [String] the class of the Active Job job that this job runs, which its metrics name, rather than this
      # class, which runs every Active Job job, see #rocket_job_class_name of a job.
      def rocket_job_class_name
        active_job_class || super
      end

      # Returns [Hash] the named tags of every entry logged while this job runs, those of every job, whose `job_class`
      # is the class of the Active Job job, see #rocket_job_class_name, with the id that Active Job gave it as
      # `job_id`, as Active Job tags the entries that the job logs itself, and the id of this job as
      # `provider_job_id`, as Rails Semantic Logger tags a job that another queue runs for Active Job. So every entry
      # of the run is found by either id, rather than the job's own entries by one and Rocket Job's by the other.
      def rocket_job_log_tags
        return super unless active_job_id

        super.merge(job_id: active_job_id, provider_job_id: id.to_s)
      end
    end
  end
end

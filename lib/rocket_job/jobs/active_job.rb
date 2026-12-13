module RocketJob
  module Jobs
    # Used to wrap an Active Job
    class ActiveJob < RocketJob::Job # :nodoc:
      field :data, type: Hash
      field :active_job_id, type: String
      field :active_job_class, type: String
      field :active_job_queue, type: String

      def perform
        ::ActiveJob::Base.execute data
      end

      # Returns [Hash] the named tags of every entry logged while this job runs: the id that Active Job gave the job
      # as `job_id`, as Active Job tags the entries that the job logs itself, and the id of this job as
      # `provider_job_id`, as Rails Semantic Logger tags a job that another queue runs for Active Job. So every entry
      # of the run is found by either id, rather than the job's own entries by one and Rocket Job's by the other.
      def rocket_job_log_tags
        return super unless active_job_id

        {job_id: active_job_id, provider_job_id: id.to_s}
      end
    end
  end
end

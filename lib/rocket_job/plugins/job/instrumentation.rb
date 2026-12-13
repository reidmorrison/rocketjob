require "active_support/concern"

module RocketJob
  module Plugins
    module Job
      # Records the metrics of a job's life, see RocketJob::Metrics: the job created, and once it has started, how
      # long it ran until it completed, failed or was aborted, whichever process makes the change, such as a worker,
      # or Mission Control aborting the job. The workers time the work that they do themselves.
      module Instrumentation
        extend ActiveSupport::Concern

        included do
          after_create :rocket_job_instrument_created

          after_complete :rocket_job_instrument_completed
          after_fail :rocket_job_instrument_failed
          after_abort :rocket_job_instrument_aborted
        end

        private

        def rocket_job_instrument_created
          RocketJob::Metrics.created(self.class)
        end

        def rocket_job_instrument_completed(*)
          RocketJob::Metrics.job_ended(self.class, started_at, completed_at || Time.now)
        end

        # Takes the failure that the `fail` event was given, rather than reading the job's `exception`, which belongs
        # to the job and its plugins: the after callbacks of a plugin included later run first, such as the Retry
        # plugin's, which queues the job again and clears its `completed_at`.
        def rocket_job_instrument_failed(_worker_name = nil, exception_or_message = nil)
          error_type = RocketJob::JobException.failure_class_name(exception_or_message) || RocketJob::Metrics::OTHER
          RocketJob::Metrics.job_ended(self.class, started_at, completed_at || Time.now, error_type)
        end

        def rocket_job_instrument_aborted(*)
          RocketJob::Metrics.job_ended(self.class, started_at, completed_at || Time.now, RocketJob::Metrics::ABORTED)
        end
      end
    end
  end
end

require "active_support/concern"

module RocketJob
  module Plugins
    module Job
      # Records the metrics of a job's life, see RocketJob::Metrics: the job created, how long it waited for a worker
      # once it starts, and how long it ran once it completed, failed or was aborted, whichever process makes the
      # change, such as a worker, or Mission Control aborting the job. The workers time the work that they do
      # themselves.
      module Instrumentation
        extend ActiveSupport::Concern

        included do
          after_create :rocket_job_instrument_created

          before_start :rocket_job_instrument_ready_at
          after_start :rocket_job_instrument_started

          before_complete :rocket_job_instrument_run
          before_fail :rocket_job_instrument_run
          before_abort :rocket_job_instrument_run
          after_complete :rocket_job_instrument_completed
          after_fail :rocket_job_instrument_failed
          after_abort :rocket_job_instrument_aborted
        end

        private

        def rocket_job_instrument_created
          RocketJob::Metrics.created(rocket_job_class_name)
        end

        # Reads when this job became ready to run, see Plugins::Job::Model#rocket_job_ready_at, before it starts: by
        # when it last started before, since starting it sets its `started_at` first, see Plugins::Job::StateMachine.
        def rocket_job_instrument_ready_at(*)
          @rocket_job_instrument_ready_at = rocket_job_ready_at(started_at_was)
        end

        # Records how long this job waited, once a worker started it: not when it runs inline, see
        # Plugins::Job::Worker#perform_now, whose `start` names no worker, nor when an after_start callback of a plugin
        # included later, which runs first, queued it again, as Plugins::ProcessingWindow does outside its window.
        def rocket_job_instrument_started(worker_name = nil)
          return unless worker_name && running?

          RocketJob::Metrics.queue_wait(rocket_job_class_name, @rocket_job_instrument_ready_at, started_at)
        ensure
          @rocket_job_instrument_ready_at = nil
        end

        # Notes when the run that the event ends started, before the event changes the state, or nil when it ends none:
        # a job that is running has a run to end, and so has one that is paused, whose run goes on once it resumes (one
        # paused before it started has no started_at). One that failed or is queued has none, such as a job aborted
        # after it failed, whose run was recorded when it failed. Read now, since an after callback of a plugin included
        # later, which runs first, can clear it, as the Retry plugin's retry of a batch job whose before_batch failed.
        def rocket_job_instrument_run(*)
          @rocket_job_instrument_run_started_at = (started_at if running? || paused?)
        end

        def rocket_job_instrument_completed(*)
          run_started_at = rocket_job_instrument_run_started_at
          RocketJob::Metrics.job_ended(rocket_job_class_name, run_started_at, completed_at || Time.now) if run_started_at
        end

        # Takes the failure that the `fail` event was given, rather than reading the job's `exception`, which belongs
        # to the job and its plugins: the after callbacks of a plugin included later run first, such as the Retry
        # plugin's, which queues the job again and clears its `completed_at`.
        def rocket_job_instrument_failed(_worker_name = nil, exception_or_message = nil)
          run_started_at = rocket_job_instrument_run_started_at
          return unless run_started_at

          error_type = RocketJob::JobException.failure_class_name(exception_or_message) || RocketJob::Metrics::OTHER
          RocketJob::Metrics.job_ended(rocket_job_class_name, run_started_at, completed_at || Time.now, error_type)
        end

        def rocket_job_instrument_aborted(*)
          run_started_at = rocket_job_instrument_run_started_at
          return unless run_started_at

          RocketJob::Metrics.job_ended(rocket_job_class_name, run_started_at, completed_at || Time.now, RocketJob::Metrics::ABORTED)
        end

        # Returns [Time|nil] when the run that the event just ended started, see #rocket_job_instrument_run, once only.
        def rocket_job_instrument_run_started_at
          run_started_at                        = @rocket_job_instrument_run_started_at
          @rocket_job_instrument_run_started_at = nil
          run_started_at
        end
      end
    end
  end
end

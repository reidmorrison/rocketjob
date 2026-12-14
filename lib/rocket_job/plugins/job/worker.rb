require "active_support/concern"

# Worker behavior for a job
module RocketJob
  module Plugins
    module Job
      module Worker
        extend ActiveSupport::Concern

        module ClassMethods
          # Run this job now.
          #
          # The job is not saved to the database since it is processed entirely in memory
          # As a result before_save and before_destroy callbacks will not be called.
          # Validations are still called however prior to calling #perform
          #
          # Note:
          # - Only batch throttles are checked when perform_now is called.
          def perform_now(args)
            job = new(args)
            yield(job) if block_given?
            job.perform_now
            job
          end

          # Requeues all jobs that were running on a server that died
          def requeue_dead_server(server_name)
            # Need to requeue paused, failed since user may have transitioned job before it finished
            with(read: {mode: :primary}) do |conn|
              conn.where(:state.in => %i[running paused failed]).each do |job|
                job.requeue!(server_name) if job.may_requeue?(server_name)
              end
            end
          end
        end

        # Runs the job now in the current thread.
        #
        # Validations are called prior to running the job.
        #
        # The job is not saved and therefore the following callbacks are _not_ called:
        # * before_save
        # * after_save
        # * before_create
        # * after_create
        #
        # Exceptions are _not_ suppressed and should be handled by the caller.
        def perform_now
          raise(::Mongoid::Errors::Validations, self) unless valid?

          worker = RocketJob::Worker.new
          start if may_start?
          # Re-Raise exceptions
          rocket_job_work(worker, true) if running?
          @rocket_job_output
        end

        def perform(*)
          raise NotImplementedError
        end

        # Fail this job in the event of an exception.
        #
        # The job is automatically saved only if an exception is raised in the supplied block.
        #
        # re_raise_exceptions: [true|false]
        #   Re-raise the exception after updating the job
        #   Default: false
        def fail_on_exception!(re_raise_exceptions = false, &)
          SemanticLogger.named_tagged(**rocket_job_log_tags, &)
        rescue Exception => e
          SemanticLogger.named_tagged(**rocket_job_log_tags) do
            # Not a guard clause: the `fail` event clears `worker_name`, so the
            # branches are not equivalent and must not be collapsed.
            # rubocop:disable-next Style/GuardClause
            if failed? || !may_fail?
              self.exception = JobException.from_exception(e, worker_name: worker_name)
            else
              fail(worker_name, e)
            end

            # Prevent validation failures from failing the job
            save(validate: false) unless new_record? || destroyed?

            raise e if re_raise_exceptions
          end
        end

        # Returns [Hash] the named tags of every entry logged while this job runs, by any logger: the class whose code it
        # runs, see #rocket_job_class_name, as `job_class`, and its id, as `job_id`, the names that Active Job uses, and
        # that Rails Semantic Logger's Logs dashboard filters by.
        def rocket_job_log_tags
          {job_class: rocket_job_class_name, job_id: id.to_s}
        end

        # Works on this job
        #
        # Returns [true|false] whether this job has no more work immediately available, as RocketJob::Worker#work_on
        # reads it: always false, so that the worker looks for its next job at once. A batch job overrides it.
        #
        # If an exception is thrown the job is marked as failed and the exception
        # is set in the job itself.
        #
        # Thread-safe, can be called by multiple threads at the same time
        def rocket_job_work(_worker, re_raise_exceptions = false)
          raise(ArgumentError, "Job must be started before calling #rocket_job_work") unless running?

          fail_on_exception!(re_raise_exceptions) do
            RocketJob::Metrics.process(rocket_job_class_name) do
              if _perform_callbacks.empty?
                @rocket_job_output = perform
              else
                # Allows @rocket_job_output to be modified by after/around callbacks
                run_callbacks(:perform) do
                  # Allow callbacks to fail, complete or abort the job
                  @rocket_job_output = perform if running?
                end
              end
            end

            if new_record? || destroyed?
              complete if may_complete?
            else
              may_complete? ? complete! : save!
            end
          end
          false
        end

        # Returns [Array<ActiveWorker>] the worker working on this job while it is running, otherwise none. Given a server
        # name, only a worker on that server.
        def rocket_job_active_workers(server_name = nil)
          return [] if !running? || (server_name && !worker_on_server?(server_name))

          [ActiveWorker.new(worker_name, started_at, self)]
        end
      end
    end
  end
end

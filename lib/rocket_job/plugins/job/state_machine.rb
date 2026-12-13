require "active_support/concern"

module RocketJob
  module Plugins
    module Job
      # State machine for RocketJob::Job
      module StateMachine
        extend ActiveSupport::Concern

        included do
          # State Machine events and transitions
          #
          #   :queued -> :running -> :completed
          #                       -> :paused     -> :running (if started )
          #                                      -> :queued ( if no started )
          #                                      -> :aborted
          #                       -> :failed     -> :aborted
          #                                      -> :queued
          #                       -> :aborted
          #                       -> :queued (when a worker dies)
          #           -> :aborted
          aasm column: :state, whiny_persistence: true do
            # Job has been created and is queued for processing ( Initial state )
            state :queued, initial: true

            # Job is running
            state :running

            # Job has completed processing ( End state )
            state :completed

            # Job is temporarily paused and no further processing will be completed
            # until this job has been resumed
            state :paused

            # Job failed to process and needs to be manually re-tried or aborted
            state :failed

            # Job was aborted and cannot be resumed ( End state )
            state :aborted

            event :start do
              transitions from: :queued, to: :running
            end

            event :complete do
              transitions from: :running, to: :completed
            end

            event :fail do
              transitions from: :queued, to: :failed
              transitions from: :running, to: :failed
              transitions from: :paused, to: :failed
            end

            event :retry do
              transitions from: :failed, to: :queued
            end

            event :pause do
              transitions from: :running, to: :paused, if: :pausable?
              # All jobs are pausable prior to starting the job.
              transitions from: :queued, to: :paused
            end

            event :resume do
              transitions from: :paused, to: :running, if: -> { pausable? && started_at }
              # All jobs paused before processing started are pausable.
              transitions from: :paused, to: :queued, unless: -> { started_at }
            end

            event :abort do
              transitions from: :running, to: :aborted
              transitions from: :queued, to: :aborted
              transitions from: :failed, to: :aborted
              transitions from: :paused, to: :aborted
            end

            event :requeue do
              transitions from:  :running, to: :queued,
                          if:    ->(server_name) { worker_on_server?(server_name) },
                          after: :rocket_job_clear_started_at
            end
          end
          # @formatter:on

          # By default all jobs are not pausable / resumable
          class_attribute(:pausable, instance_predicate: false)
          self.pausable = false

          # Define a before and after callback method for each event
          state_machine_define_event_callbacks(*aasm.state_machine.events.keys)

          before_start :rocket_job_set_started_at
          before_complete :rocket_job_set_completed_at, :rocket_job_mark_complete
          before_fail :rocket_job_set_completed_at, :rocket_job_increment_failure_count, :rocket_job_set_exception
          before_pause :rocket_job_set_completed_at
          before_abort :rocket_job_set_completed_at
          before_retry :rocket_job_clear_exception
          before_resume :rocket_job_clear_completed_at
          after_complete :rocket_job_destroy_on_complete

          # Pause all running jobs
          def self.pause_all
            running.each(&:pause!)
          end

          # Resume all paused jobs
          def self.resume_all
            paused.each(&:resume!)
          end
        end

        # All regular jobs can be paused or resumed whilst queued.
        def pausable?
          queued? || paused? || pausable
        end

        # Returns [true|false] whether this job can be paused while it runs, see `pausable`, so that a paused job with a
        # `started_at` was paused while it ran, and resumes to running. One that cannot was paused while queued.
        # Overridden by batch, which can be paused while it processes its slices.
        def pausable_while_running?
          pausable
        end

        # Clears the start of the last run of this paused job, as a job that is queued again forgets it, and saves it
        # while it is still paused, so that it resumes to queued. For a job that was paused while queued after it ran
        # before, such as one that failed and was retried, which resumes to running otherwise, where no worker runs it,
        # see #pausable_while_running?.
        #
        # Returns [true|false] whether it was saved: false once it is no longer paused.
        def clear_started_at_while_paused!
          return false unless paused?

          rocket_job_clear_started_at
          rocket_job_save_in_state(:started_at, :worker_name)
        end

        private

        # Sets the exception child object for this job based on the
        # supplied Exception instance or message
        def rocket_job_set_exception(worker_name = nil, exc_or_message = nil)
          if exc_or_message.is_a?(Exception)
            self.exception        = JobException.from_exception(exc_or_message)
            exception.worker_name = worker_name
          else
            build_exception(
              class_name:  "RocketJob::JobException",
              message:     exc_or_message,
              backtrace:   [],
              worker_name: worker_name
            )
          end
        end

        def rocket_job_set_started_at(worker_name = nil)
          self.started_at  = Time.now
          self.worker_name = worker_name if worker_name
        end

        def rocket_job_mark_complete
          self.percent_complete = 100
        end

        def rocket_job_increment_failure_count
          self.failure_count += 1
        end

        def rocket_job_clear_exception
          self.completed_at = nil
          self.exception    = nil
          self.worker_name  = nil
        end

        def rocket_job_set_completed_at
          self.completed_at = Time.now
          self.worker_name  = nil
        end

        def rocket_job_clear_completed_at
          self.completed_at = nil
        end

        def rocket_job_clear_started_at
          self.started_at  = nil
          self.worker_name = nil
        end

        def rocket_job_destroy_on_complete
          destroy if destroy_on_complete && !new_record?
        end
      end
    end
  end
end

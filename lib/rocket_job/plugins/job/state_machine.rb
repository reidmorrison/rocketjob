require "active_support/concern"

module RocketJob
  module Plugins
    module Job
      # State machine for RocketJob::Job
      module StateMachine
        extend ActiveSupport::Concern

        class_methods do
          # Returns [Hash<Symbol:Integer>] the number of jobs of this class in each state, those of its subclasses
          # included, see RocketJob::Plugins::StateMachine, with the queued jobs also separated into:
          #   :queued_now are jobs that are awaiting processing and can be processed now.
          #   :scheduled are jobs scheduled to run in the future.
          #
          # Note: If there are no jobs in that particular state then the hash will not have a value for it
          #
          # Example jobs in every state:
          #   RocketJob::Job.counts_by_state
          #   # => {
          #          :aborted => 1,
          #          :completed => 37,
          #          :failed => 1,
          #          :paused => 3,
          #          :queued => 4,
          #          :running => 1,
          #          :queued_now => 1,
          #          :scheduled => 3
          #        }
          def counts_by_state
            counts = super
            # Calculate :queued_now and :scheduled if there are queued jobs
            if (queued_count = counts[:queued])
              scheduled_count = scheduled.count
              if scheduled_count.positive?
                queued_now_count    = queued_count - scheduled_count
                counts[:queued_now] = queued_now_count if queued_now_count.positive?
                counts[:scheduled]  = scheduled_count
              else
                counts[:queued_now] = queued_count
              end
            end
            counts
          end
        end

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
              # All jobs are pausable prior to starting the job. One that ran before, such as a job that failed and was
              # retried, is no longer started, so that it resumes to queued, where a worker can start it again.
              transitions from: :queued, to: :paused, after: :rocket_job_clear_started_at
            end

            event :resume do
              # A job paused while it ran is still started.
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

          # Pause all running jobs that can be paused, see #pausable?. The others keep running.
          def self.pause_all
            running.each { |job| job.pause! if job.may_pause? }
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

        private

        # Sets the exception child object for this job based on the
        # supplied Exception instance or message
        def rocket_job_set_exception(worker_name = nil, exc_or_message = nil)
          rocket_job_assign_exception(JobException.from_failure(exc_or_message, worker_name: worker_name))
        end

        # Sets the exception of this job, or clears it with nil, for the next save of the job to write, with the state
        # of the transition that changes it. Assigning `exception=` would write it to a saved job at once, before AASM
        # checks or saves the transition, so a retry that is refused, such as one that is not valid, would already
        # have removed it, and a `fail` without a save would have saved the exception without its state.
        def rocket_job_assign_exception(exception)
          assign_attributes(exception: exception)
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
          rocket_job_assign_exception(nil)
          self.worker_name = nil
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

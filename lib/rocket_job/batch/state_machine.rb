require "active_support/concern"

module RocketJob
  module Batch
    # State machine for sliced jobs
    module StateMachine
      extend ActiveSupport::Concern

      included do
        # Replaces the transitions of the retry and requeue events, keeping the callbacks that they already have, such as
        # those of a parent class, or of a plugin included before this module.
        aasm.state_machine.add_event(:retry, aasm.state_machine.events[:retry].options.dup) do
          # Retry before_batch
          transitions from:  :failed, to: :queued,
                      if:    -> { (sub_state == :before) || sub_state.nil? },
                      after: :rocket_job_requeue_sub_state_before
          # Retry perform and after_batch
          transitions from:  :failed, to: :running,
                      if:    -> { sub_state != :before },
                      after: :rocket_job_requeue_sub_state_after
        end

        aasm.state_machine.add_event(:requeue, aasm.state_machine.events[:requeue].options.dup) do
          # Requeue perform
          transitions from:  :running, to: :running,
                      if:    ->(_server_name) { sub_state == :processing },
                      after: :rocket_job_requeue_sub_state_processing
          # Requeue after_batch
          transitions from:  :running, to: :running,
                      if:    ->(server_name) { worker_on_server?(server_name) && (sub_state == :after) },
                      after: :rocket_job_requeue_sub_state_after
          # Requeue before_batch
          transitions from:  :running, to: :queued,
                      if:    ->(server_name) { worker_on_server?(server_name) && (sub_state == :before) },
                      after: :rocket_job_requeue_sub_state_before
        end

        before_start :rocket_job_sub_state_before
        before_complete :rocket_job_clear_sub_state
        after_abort :cleanup!
        after_retry :rocket_job_requeue_failed_slices
        after_destroy :cleanup!
      end

      # Drop the input and output collections
      def cleanup!
        input_categories.each { |category| input(category).drop }
        output_categories.each { |category| output(category).drop }
      end

      # A batch job can only be paused:
      # - Whilst Queued (before processing), or already paused.
      # - During processing.
      #
      # I.e. Not during before_batch and after_batch.
      def pausable?
        queued? || paused? || (running? && (sub_state == :processing))
      end

      private

      # Is this job still being processed
      def rocket_job_processing?
        running? && (sub_state == :processing)
      end

      def rocket_job_sub_state_before
        self.sub_state = :before unless sub_state
      end

      def rocket_job_clear_sub_state
        self.sub_state = nil
      end

      # Called after a job in sub_state: :before is retried or requeued, so its before_batch callbacks run again, without
      # what they uploaded the last time, see Batch::IO#rocketjob_undo_before_batch.
      def rocket_job_requeue_sub_state_before
        rocketjob_undo_before_batch
        self.sub_state   = nil
        self.started_at  = nil
        self.worker_name = nil
      end

      def rocket_job_requeue_sub_state_after
        self.sub_state   = :processing
        self.worker_name = nil
      end

      def rocket_job_requeue_sub_state_processing(server_name)
        self.worker_name = nil
        input.requeue_running(server_name)
      end

      # Also retry failed slices when the job itself is re-tried
      def rocket_job_requeue_failed_slices
        input.requeue_failed
      end
    end
  end
end

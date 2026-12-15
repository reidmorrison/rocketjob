require "active_support/concern"

module RocketJob
  module Plugins
    # Wraps every #perform call with an Active Record transaction / unit or work.
    #
    # If the perform raises an exception it will cause any database changes to be rolled back.
    #
    # For Batch Jobs the transaction is at the slice level so that the entire slice succeeds,
    # or is rolled back. A slice whose transaction rolled back is therefore processed again from
    # its first record, rather than from the record that failed, and the results of that attempt
    # replace those of the attempt that failed. A slice that fails once its transaction committed,
    # such as in an after_slice callback that runs outside the transaction, is not processed again.
    # A slice whose records are not processed, such as once a before_slice callback paused the job,
    # rolls back too.
    #
    # Example:
    #   # Update User and create an Audit entry as a single database transaction.
    #   # If Audit.create! fails then the user change will also be rolled back.
    #   class MyJob < RocketJob::Job
    #     include RocketJob::Plugins::Transaction
    #
    #     def perform
    #       u = User.find(name: 'Jack')
    #       u.age = 21
    #       u.save!
    #
    #       Audit.create!(table: 'user', description: 'Changed age to 21')
    #     end
    #   end
    #
    # Performance
    # - On CRuby an empty transaction block call takes about 1ms.
    # - On JRuby an empty transaction block call takes about 55ms.
    #
    # Note:
    # - This plugin will only be activated if ActiveRecord has been loaded first.
    module Transaction
      extend ActiveSupport::Concern

      included do
        if defined?(ActiveRecord::Base)
          around_perform(:rocket_job_transaction) unless include?(RocketJob::Batch)

          # Wraps each slice of a batch job instead, whether this plugin is included before or after RocketJob::Batch.
          rocket_job_batch_plugin do
            skip_callback(:perform, :around, :rocket_job_transaction, raise: false)
            around_slice(:rocket_job_slice_transaction)
          end
        end
      end

      private

      def rocket_job_transaction(&)
        ActiveRecord::Base.transaction(&)
      end

      # Processes the slice within a transaction, whose changes last only once it commits, see
      # Sliced::Slice#hold_changes: an attempt whose transaction rolled back, such as one whose record raised, or whose
      # server died, left none of what its records changed behind, so the next attempt processes every record of the
      # slice again, rather than only those after the records that it processed.
      #
      # Commits only once the slice callbacks within the transaction processed the records of the slice, as they answer,
      # see Batch::Worker#rocket_job_process_slice: it rolls back what the callbacks changed once one of them halted
      # them, or stopped the job, since the slice is processed again, once its job is retried or resumed.
      def rocket_job_slice_transaction
        rocket_job_slice.hold_changes
        processed = false
        rocket_job_transaction do
          processed = yield
          raise(ActiveRecord::Rollback) unless processed
        end
        rocket_job_slice.commit_changes if processed
      end
    end
  end
end

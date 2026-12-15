require "active_support/concern"

module RocketJob
  module Plugins
    # Wraps every #perform call with an Active Record transaction / unit or work.
    #
    # If the perform raises an exception it will cause any database changes to be rolled back.
    #
    # For Batch Jobs the transaction is at the slice level so that the entire slice succeeds,
    # or is rolled back. A slice that failed once its transaction rolled back is therefore processed
    # again from its first record, rather than from the record that failed, and the results of that
    # attempt replace those of the attempt that failed. A slice that fails once its transaction
    # committed, such as in an after_slice callback that runs outside the transaction, is not
    # processed again. A slice whose records are not processed, such as once a before_slice callback
    # paused the job, rolls back too, while a record that raises ActiveRecord::Rollback rolls back the
    # slice and leaves it done: a failure after it, such as in an after_slice callback outside the
    # transaction, processes none of its records again.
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
      # Rolls back what the slice callbacks within the transaction changed once they halted before the records of the
      # slice, see Batch::Worker#rocket_job_slice_halted?, such as once a before_slice callback threw :abort or paused
      # the job, since they run again when the slice is processed, once its job is retried or resumed. A record that
      # raises ActiveRecord::Rollback rolls back the transaction too, which rescues it, but the slice is then done, as
      # though the records after it were processed, so the attempt ends, as one that committed, and a failure after it,
      # such as in an after_slice callback outside the transaction, processes none of the records of the slice again,
      # see Batch::Worker#rocket_job_process_slice.
      #
      # The exception that rolls back the transaction once the records ran undid what they changed, so it ended them,
      # see Batch::Worker#rocket_job_records_ended_by: also once a callback within the transaction rescued the
      # exception of a record, which leaves the slice done, and then something else within it failed, such as an
      # after_slice callback, or the commit, since the slice then failed without the changes that it was done with,
      # and its retry processes every record again. Active Record raises the exception of an after_commit callback from
      # the transaction too, once it committed, which is taken as one that rolled it back, so the retry of such a slice
      # processes every record again, as it does for a slice without a rescued record.
      def rocket_job_slice_transaction
        rocket_job_slice.hold_changes
        begin
          rocket_job_transaction do
            yield
            raise(ActiveRecord::Rollback) if rocket_job_slice_halted?
          end
        rescue Exception => e
          rocket_job_records_ended_by(e) unless rocket_job_slice_halted?
          raise
        end
        rocket_job_slice.commit_changes unless rocket_job_slice_halted?
      end
    end
  end
end

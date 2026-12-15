require "active_support/concern"

module RocketJob
  module Batch
    module Worker
      extend ActiveSupport::Concern

      # Raised for a slice whose callbacks halted before its records were processed, see #rocket_job_process_slice,
      # which fails the slice, as an exception in a before_slice callback does.
      class SliceHalted < RuntimeError
      end

      included do
        # While working on a slice, the current slice is available via this reader, with the record number of the
        # record being processed, and the line of its file that it starts on, or nil when it is not a line of a file,
        # see Sliced::Slice#current_record_number and #current_line_number.
        attr_reader :rocket_job_slice, :rocket_job_record_number, :rocket_job_line_number

        private

        attr_writer :rocket_job_slice, :rocket_job_record_number, :rocket_job_line_number
      end

      # Processes records in each available slice for this job. Slices are processed
      # one at a time to allow for concurrent calls to this method to increase
      # throughput. Processing will continue until there are no more slices available
      # for this job.
      #
      # Returns [true|false] whether this job has no more work immediately available, see RocketJob::Worker#work_on:
      # true when no slice is queued, or the job is throttled, so that the worker waits before it looks for work again;
      # false when it can look for the next job at once, such as once this job is no longer running, or after
      # Config.re_check_seconds, so that a job with a higher priority can interrupt it.
      #
      # Slices are destroyed after their records are successfully processed
      #
      # If an exception was thrown the entire slice of records is marked as failed.
      #
      # Workers can call it at the same time, each on its own instance of the job, since each worker claims a slice
      # before it processes it. An instance is not thread-safe: it holds the slice that it is processing.
      def rocket_job_work(worker, re_raise_exceptions = false)
        raise "Job must be started before calling #rocket_job_work" unless running?

        start_time = Time.now
        if sub_state != :processing
          fail_on_exception!(re_raise_exceptions) { rocket_job_batch_callbacks(worker) }
          return false unless running?
        end

        SemanticLogger.named_tagged(**rocket_job_log_tags) do
          until worker.shutdown?
            slice = input.next_slice(worker.name)
            if slice
              # Grab a slice before checking the throttle to reduce concurrency race condition.
              return true if slice.fail_on_exception!(re_raise_exceptions) { rocket_job_batch_throttled?(slice, worker) }
              next if slice.failed?

              slice.fail_on_exception!(re_raise_exceptions) { rocket_job_process_slice(slice) }
              # A slice callback, or `#perform`, can fail, pause or abort the job.
              break unless running?
            elsif record_count && fail_on_exception!(re_raise_exceptions) { rocket_job_batch_complete?(worker.name) }
              return false
            else
              logger.debug "No more work available for this job"
              worker.add_to_current_filter(throttle_filter_id)
              return true
            end

            # Allow new jobs with a higher priority to interrupt this job
            break if (Time.now - start_time) >= Config.re_check_seconds
          end
        end
        false
      end

      # Returns [Array<ActiveWorker>] All workers actively working on this job
      def rocket_job_active_workers(server_name = nil)
        servers = []
        case sub_state
        when :before, :after
          if running? && (server_name.nil? || worker_on_server?(server_name))
            servers << ActiveWorker.new(worker_name, started_at, self)
          end
        when :processing
          query = input.running
          query = query.where(worker_name: RocketJob::Worker.on_server_pattern(server_name)) if server_name
          query.each do |slice|
            servers << ActiveWorker.new(slice.worker_name, slice.started_at, self)
          end
        end
        servers
      end

      def rocket_job_batch_throttled?(slice, worker)
        # Asking the throttle for its filter, as the next line does, and for its description can raise, see
        # ThrottleDefinition, as can saving the description. Such an exception fails the slice (see #rocket_job_work),
        # which must then still be held by this worker, so the slice is given back last, after everything else that can
        # raise: once given back, another worker can claim it. A throttle whose filter is nil or false throttles nothing,
        # see ThrottleDefinitions#matching_throttle_and_filter.
        throttle, filter = self.class.rocket_job_batch_throttles.matching_throttle_and_filter(self, slice)
        unless throttle
          rocket_job_clear_throttled
          return false
        end

        worker.add_to_current_filter(filter)
        rocket_job_set_throttled(throttle.extract_description(self, slice))
        RocketJob::Metrics.throttled(rocket_job_class_name, throttle.name)
        # Restore retrieved slice so that other workers can process it later.
        input.give_back(slice)
        true
      end

      # Record why this batch job's slices are being throttled, for visibility in
      # Mission Control.
      #
      # Unlike a simple job, a running batch job document is shared by every worker
      # and is deliberately not written on each poll (see Worker#find_and_assign_job).
      # The reason is therefore persisted with a guarded conditional update so the
      # shared document is only written when the reason actually changes, not on
      # every throttled poll.
      def rocket_job_set_throttled(reason)
        return if throttled_by == reason

        self.class.with(write: {w: 1}) do |query|
          query.where(id: id, state: :running, :throttled_by.ne => reason).
            update_all("$set" => {throttled_by: reason, throttled_at: Time.now})
        end
        self.throttled_by = reason
      end

      # Clear the throttle reason once slices are flowing again.
      #
      # Gated on the in-memory value so a worker that never throttled this job
      # issues no database round trip per slice; only a worker that previously set
      # a reason clears it, with a guarded update to avoid a redundant write.
      def rocket_job_clear_throttled
        return if throttled_by.nil?

        self.class.with(write: {w: 1}) do |query|
          query.where(id: id, :throttled_by.ne => nil).
            update_all("$unset" => {throttled_by: "", throttled_at: ""})
        end
        self.throttled_by = nil
      end

      # Process a single slice from Mongo
      # Once the slice has been successfully processed it will be removed from the input collection
      # Returns [Integer] the number of records successfully processed
      #
      # A before_slice callback can fail, pause or abort the job, which halts the slice callbacks, see
      # Batch::Callbacks::SLICE_TERMINATOR, and leaves the slice unprocessed: it is queued again, as it was before its
      # worker claimed it, to be processed once the job runs again, such as after it is retried or resumed.
      #
      # A slice callback that halts the slice callbacks while the job still runs, such as a before_slice callback that
      # calls `throw(:abort)`, or an around_slice callback that does not yield, leaves the slice unprocessed too: it
      # raises SliceHalted, which fails the slice, as an exception in a before_slice callback does, so that its records
      # are processed once it is retried, rather than removed as though they were processed.
      #
      # An around_slice callback, such as the transaction of RocketJob::Plugins::Transaction, can ask whether the slice
      # callbacks halted before the records, once it yielded, see #rocket_job_slice_halted?. A slice is given back, or
      # fails, once the callbacks returned, rather than with a `throw` from within them, which Active Record takes as a
      # transaction block that completed, and commits.
      #
      # An around_slice callback that rescues the exception of a record, such as the transaction of
      # RocketJob::Plugins::Transaction rescues ActiveRecord::Rollback, leaves the slice done, as though the records
      # after it were processed. So when the slice then fails, such as in an after_slice callback that runs outside that
      # callback, it is pointed after its last record, see Sliced::Slice#skip_unprocessed_records, as a slice that fails
      # once every record is processed: it has no failed record, and its retry processes none of its records again.
      #
      # Records how long the slice took, see RocketJob::Metrics.slice, unless it was given back.
      def rocket_job_process_slice(slice, &block)
        @rocket_job_slice = slice
        count             = 0

        processed =
          RocketJob::Metrics.slice(rocket_job_class_name) do
            # Until the callbacks run the block while the job runs, which they never do once a callback halted them.
            @rocket_job_slice_halted = true
            run_callbacks(:slice) do
              # An around_slice callback can stop the job, and still yield: its after_slice callbacks are skipped too,
              # see Batch::Callbacks::SLICE_PROCESSED.
              next false unless running?

              # Before the records, since an around_slice callback can rescue the exception of a record, such as the
              # transaction of RocketJob::Plugins::Transaction rescues ActiveRecord::Rollback: the slice is then done,
              # as though the records after it were processed.
              @rocket_job_slice_halted = false
              count = rocket_job_perform_slice(slice, &block)
              true
            rescue Exception => e
              # Only the records can raise here.
              rocket_job_records_ended_by(e)
              raise
            end
            if @rocket_job_slice_halted
              # A callback that also stopped the job, such as by pausing it, leaves the slice to be given back.
              throw(RocketJob::Metrics::SLICE_NOT_PROCESSED) unless running?

              raise(SliceHalted, "A slice callback halted the slice before its records were processed, such as with " \
                                 "throw(:abort) in a before_slice callback, or an around_slice callback that did not yield")
            end
            true
          end

        if processed
          # On successful completion remove the slice from the input queue
          # TODO: Add option to complete slice instead of destroying it to retain input data.
          slice.destroy
        else
          # As a throttled slice is given back: only this slice, rather than the running slices of every worker whose
          # name starts with this one's.
          input.give_back(slice)
        end
        count
      rescue Exception => e
        # The slice was done once a callback rescued the exception that ended its records, so an exception that is not
        # that one, nor raised while it was being rescued, see #rocket_job_records_rescued?, fails a slice whose records
        # were all processed, such as that of an after_slice callback outside the callback that rescued it.
        slice.skip_unprocessed_records if rocket_job_records_rescued?(e)
        raise
      ensure
        @rocket_job_slice             = nil
        @rocket_job_slice_halted      = nil
        @rocket_job_records_exception = nil
      end

      # Records the supplied exception as the one that ended the records of the slice being processed, see
      # #rocket_job_records_rescued?: the exception that one of them raised, see #rocket_job_process_slice, or one that
      # undid what they changed, such as the exception that rolled back the transaction of the slice, see
      # RocketJob::Plugins::Transaction, also once a callback within the transaction rescued the exception of a record,
      # so that a slice that fails with it is not done, and its retry processes its records again.
      def rocket_job_records_ended_by(exception)
        @rocket_job_records_exception = exception
      end

      # Returns [true|false] whether a slice callback rescued the exception that ended the records of the slice being
      # processed, see #rocket_job_records_ended_by, rather than raised the supplied exception for it: true once one of
      # its records raised, and the supplied exception is neither that exception, nor one that has it as its cause, as
      # Ruby sets the cause of an exception raised while another is being rescued, such as one that wraps it.
      #
      # So an around_slice callback that rescues the exception of a record, and then raises another once its rescue
      # clause has ended, fails the slice as done, as it would have left it without raising, so that the retry of the
      # slice processes none of its records again.
      def rocket_job_records_rescued?(exception)
        return false unless @rocket_job_records_exception

        exception = exception.cause until exception.nil? || exception.equal?(@rocket_job_records_exception)
        exception.nil?
      end

      # Returns [true|false] whether the slice callbacks halted before the records of the slice being processed, see
      # #rocket_job_process_slice: true until they run them while the job runs, such as once a before_slice callback
      # threw :abort or stopped the job, or an around_slice callback did not yield, and false once they run them, also
      # when a record then raises, whose exception an around_slice callback can rescue.
      def rocket_job_slice_halted?
        @rocket_job_slice_halted == true
      end

      # Perform individual slice without callbacks
      #
      # Resumes after the records of the slice that an earlier attempt processed, whose results are already in its
      # output, see Sliced::Writer::Output, without reading them again, see Sliced::Slice#each_unprocessed_record, which
      # yields each record with its line and record number, and points the slice at the record being processed. With
      # an input contract, see RocketJob::Batch::Contracts, each record is a record of the contract, and a blank row is
      # skipped, rather than passed to `#perform` as nil.
      #
      # Counts the records that it processed, see RocketJob::Metrics.slice_records, also when a record raises, since
      # the results of those before it are kept, and its retry resumes after them, unless what they changed did not
      # last, see Sliced::Slice#hold_changes: the retry then processes them again, which counts them again.
      def rocket_job_perform_slice(slice, &block)
        append = slice.partly_processed?
        record_number = slice.current_record_number if append
        logger.info("Resuming previously incomplete slice from record number #{record_number}") if record_number

        count = 0
        # The writer renders each result in its output category, see Sliced::Writer::Output.
        RocketJob::Sliced::Writer::Output.collect(self, input_slice: slice, append: append) do |writer|
          slice.each_unprocessed_record(input_category,
                                        contract: input_contract_for(:main)) do |record, line_number, record_number|
            # The line is only tagged for the line of a file.
            tags = line_number ? {record: record_number, line: line_number} : {record: record_number}
            SemanticLogger.named_tagged(**tags) do
              writer << rocket_job_batch_perform(slice, record, record_number, line_number, &block)
              count += 1
            end
          end
        end
        count
      ensure
        RocketJob::Metrics.slice_records(rocket_job_class_name, count)
      end

      # Perform a single record within the current slice, already parsed by its input category, see
      # Category::Input#parse, returning the result of `#perform` as the callbacks leave it.
      def rocket_job_batch_perform(slice, record, record_number = slice.current_record_number,
                                   line_number = slice.current_line_number)
        @rocket_job_record_number = record_number
        @rocket_job_line_number   = line_number

        return block_given? ? yield(record) : perform(record) if _perform_callbacks.empty?

        # @rocket_job_input and @rocket_job_output can be modified by before/around callbacks
        @rocket_job_input  = record
        @rocket_job_output = nil

        run_callbacks(:perform) do
          @rocket_job_output =
            if block_given?
              yield(@rocket_job_input)
            else
              perform(@rocket_job_input)
            end
        end

        @rocket_job_input  = nil
        result             = @rocket_job_output
        @rocket_job_output = nil
        result
      end

      # Checks for completion and runs after_batch if defined
      # Returns true if the job is now complete/aborted/failed
      def rocket_job_batch_complete?(worker_name)
        return true unless running?
        return false unless record_count

        # Only failed slices left?
        input_count  = input.count
        failed_count = input.failed.count
        if failed_count.positive? && (input_count == failed_count)
          # Reload to pull in any counters or other data that was modified.
          reload unless new_record?
          rocket_job_batch_fail!(worker_name) if may_fail?
          return true
        end

        # Any work left?
        return false if input_count.positive?

        # If the job was not saved to the queue, do not save any changes
        if new_record?
          rocket_job_batch_run_after_callbacks(false)
          return true
        end

        # Complete job iff no other worker has already completed it
        # Must set write concern to at least 1 since we need the nModified back
        result = self.class.with(write: {w: 1}) do |query|
          query.
            where(id: id, state: :running, sub_state: :processing).
            update("$set" => {sub_state: "after", worker_name: worker_name})
        end

        # Reload to pull in any counters or other data that was modified.
        reload

        if result.modified_count.positive?
          rocket_job_batch_run_after_callbacks(false)
        elsif aborted?
          # Repeat cleanup in case this worker was still running when the job was aborted
          cleanup!
        end
        true
      end

      # Fail the job
      def rocket_job_batch_fail!(worker_name)
        fail_job = true

        unless new_record?
          # Fail job iff no other worker has already finished it
          # Must set write concern to at least 1 since we need the nModified back
          result = self.class.with(write: {w: 1}) do |query|
            query.
              where(id: id, state: :running, sub_state: :processing).
              update({"$set" => {state: "failed", worker_name: worker_name}})
          end
          fail_job = false unless result.modified_count.positive?
        end

        return unless fail_job

        message        = "#{input.failed.count} slices failed to process"
        self.exception = JobException.new(message: message)
        new_record? ? fail(worker_name, message) : fail!(worker_name, message)
      end

      # Run the before_batch callbacks
      # Saves the current state before and after running callbacks if callbacks present
      #
      # Keeps what the job holds when they start, see #before_batch_state, while they run, so that a retry of the job
      # can remove what they uploaded before they run again.
      def rocket_job_batch_run_before_callbacks
        unless _before_batch_callbacks.empty?
          self.sub_state          = :before
          self.before_batch_state = rocketjob_before_batch_state
          save! unless new_record? || destroyed?
          rocket_job_batch_measure(:before_batch) { run_callbacks(:before_batch) }
        end
        self.sub_state          = :processing
        self.before_batch_state = nil
        save! unless new_record? || destroyed?
      end

      # Run the after_batch callbacks
      # Saves the current state before and after running callbacks if callbacks present
      def rocket_job_batch_run_after_callbacks(save_before = true)
        unless _after_batch_callbacks.empty?
          self.sub_state = :after
          save! if save_before && !new_record? && !destroyed?
          rocket_job_batch_measure(:after_batch) { run_callbacks(:after_batch) }
        end
        if new_record? || destroyed?
          complete if may_complete?
        else
          may_complete? ? complete! : save!
        end
      end

      # Logs how long the supplied block of the named callbacks takes, and the exception that it raises, and records
      # the duration as a metric, see RocketJob::Metrics.batch_callback.
      # Named, since Ruby 3.3.0 does not forward an anonymous block from inside another block.
      def rocket_job_batch_measure(name, &block)
        RocketJob::Metrics.batch_callback(rocket_job_class_name, name) do
          logger.measure_info(
            name.to_s,
            log_exception:      :full,
            on_exception_level: :error,
            silence:            log_level,
            &block
          )
        end
      end

      # Run Batch before and after callbacks
      def rocket_job_batch_callbacks(worker)
        # If this is the first worker to pickup this job
        case sub_state
        when :before
          rocket_job_batch_run_before_callbacks
          # Check for 0 record jobs
          rocket_job_batch_complete?(worker.name) if running?
        when :after
          rocket_job_batch_run_after_callbacks
        end
      end
    end
  end
end

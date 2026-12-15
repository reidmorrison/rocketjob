require_relative "../test_helper"

module Batch
  class WorkerTest < Minitest::Test
    class SimpleJob < RocketJob::Job
      include RocketJob::Batch

      self.destroy_on_complete = false

      input_category slice_size: 10
      output_category

      def perform(record)
        record
      end
    end

    class ExceptionJob < RocketJob::Job
      include RocketJob::Batch

      self.description         = "Exception Tester"
      self.destroy_on_complete = false

      input_category slice_size: 10
      output_category

      def perform(count)
        nil.no_method_error_please if count == 42
      end
    end

    # Fails each record with a message that is not valid UTF-8.
    class InvalidMessageJob < RocketJob::Job
      include RocketJob::Batch

      self.destroy_on_complete = false

      input_category slice_size: 10

      def perform(record)
        raise(ArgumentError, "Lookup failed for #{record}: caf\xE9")
      end
    end

    class CategoryJob < RocketJob::Job
      include RocketJob::Batch

      self.description         = "Category Tester"
      self.destroy_on_complete = false

      input_category slice_size: 10
      output_category

      # Register additional output categories for the job
      output_category(name: :main)
      output_category(name: :odd)
      output_category(name: :even)

      # Send Even counts to the main collection with odd results to the :odd
      # category
      def perform(count)
        if count.even?
          # This result will go to the default output collection / category
          count
        else
          # Specify the :odd output category as registered above
          RocketJob::Batch::Result.new(:odd, count)
        end
      end
    end

    class BadCategoryJob < RocketJob::Job
      include RocketJob::Batch

      self.destroy_on_complete = false

      # Register additional output categories for the job
      output_category(name: :main)
      output_category(name: :odd)
      output_category(name: :even)

      # Return an undefined category
      def perform(count)
        # :bad is not registered so will raise an exception
        RocketJob::Batch::Result.new(:bad, count)
      end
    end

    class CompoundCategoryJob < RocketJob::Job
      include RocketJob::Batch

      self.destroy_on_complete = false

      input_category slice_size: 10

      # Register additional output categories for the job
      output_category(name: :main)
      output_category(name: :odd)
      output_category(name: :even)

      # Returns multiple results, each
      def perform(_)
        result = RocketJob::Batch::Results.new
        # A result for the main collections
        result << RocketJob::Batch::Result.new(:main, "main")
        # Custom output collections
        result << RocketJob::Batch::Result.new(:odd, "odd")
        result << RocketJob::Batch::Result.new(:even, "even")
      end
    end

    class RecordNumberJob < RocketJob::Job
      include RocketJob::Batch

      self.destroy_on_complete = false

      input_category slice_size: 1
      output_category

      def perform(_record)
        rocket_job_record_number
      end
    end

    class BoomBatchJob < RocketJob::Job
      include RocketJob::Batch

      def perform(record)
        record
      end

      private

      def boom
        RocketJob.blah
      end
    end

    class BadBeforeBatchJob < BoomBatchJob
      before_batch :boom
    end

    class BadAfterBatchJob < BoomBatchJob
      after_batch :boom
    end

    class NoOutputRetryJob < RocketJob::Job
      include RocketJob::Batch

      self.destroy_on_complete = false

      input_category slice_size: 5

      field :exception_record, type: Integer

      # Do not try this at home. For quick testing only.
      class << self
        attr_reader :processed_records
      end

      # Do not try this at home. For quick testing only.
      def self.clear_processed_records
        @processed_records = []
      end

      @processed_records = []

      def perform(record)
        raise(ArgumentError, "This is the bad record") if record == exception_record

        self.class.processed_records << record

        logger.info("Processing record: #{record}")

        record
      end
    end

    class WithOutputRetryJob < NoOutputRetryJob
      output_category
    end

    class MultipleOutputRetryJob < NoOutputRetryJob
      output_category(name: :main)
      output_category(name: :odd)
      output_category(name: :even)

      # Returns multiple results, each
      def perform(record)
        raise(ArgumentError, "This is the bad record") if record == exception_record

        self.class.processed_records << record

        logger.info("Processing record: #{record}")

        results = RocketJob::Batch::Results.new
        results << RocketJob::Batch::Result.new(:main, record)

        category_name = record.even? ? :even : :odd
        results << RocketJob::Batch::Result.new(category_name, record)
        results
      end
    end

    # Its first before_slice callback fires the event named by `stop_with` on the job, such as pause or fail, and its
    # second counts its calls.
    class StopInBeforeSliceJob < RocketJob::Job
      include RocketJob::Batch

      self.destroy_on_complete = false

      input_category slice_size: 1
      output_category

      field :stop_with, type: String
      field :before_slice_calls, type: Integer, default: 0

      # Called before the event is fired, such as to do what another server does meanwhile.
      attr_accessor :before_stop

      # Not a field, which a worker reloads, such as once the job completes.
      attr_writer :later_before_slice_calls

      before_slice :stop_job
      before_slice :count_later_before_slice

      def later_before_slice_calls
        @later_before_slice_calls ||= 0
      end

      def perform(record)
        record
      end

      private

      def stop_job
        self.before_slice_calls += 1
        event                    = stop_with
        self.stop_with           = nil
        before_stop&.call
        public_send("#{event}!") if event
      end

      def count_later_before_slice
        self.later_before_slice_calls += 1
      end
    end

    # Its slice callbacks halt once, before the records of the slice are processed, as `halt_with` names: "abort"
    # throws :abort in a before_slice callback, "skip" is an around_slice callback that does not yield, and "pause"
    # pauses the job in a before_slice callback, and then throws :abort. Its around_slice callback can also pause the
    # job and still yield, once, as "pause_and_yield" names.
    class HaltInSliceJob < RocketJob::Job
      include RocketJob::Batch

      self.destroy_on_complete = false

      input_category slice_size: 2
      output_category

      # Not fields, which a worker reloads, such as once only failed slices are left.
      attr_accessor :halt_with
      attr_writer :after_slice_calls, :inner_before_slice_calls

      before_slice :halt_before_slice
      around_slice :skip_slice
      before_slice :count_inner_before_slice
      after_slice :count_after_slice

      # Returns [Array] the records that #perform processed, in the order that it processed them.
      def processed
        @processed ||= []
      end

      def after_slice_calls
        @after_slice_calls ||= 0
      end

      # Returns [Integer] how many times the before_slice callback within the around_slice callback ran.
      def inner_before_slice_calls
        @inner_before_slice_calls ||= 0
      end

      def perform(record)
        processed << record
        record
      end

      private

      def halt_before_slice
        return unless %w[abort pause].include?(halt_with)

        pause! if halt_with == "pause"
        self.halt_with = nil
        throw(:abort)
      end

      def skip_slice
        if halt_with == "skip"
          self.halt_with = nil
          return
        end

        if halt_with == "pause_and_yield"
          self.halt_with = nil
          pause!
        end

        yield
      end

      def count_inner_before_slice
        self.inner_before_slice_calls += 1
      end

      def count_after_slice
        self.after_slice_calls += 1
      end
    end

    class AfterBatchJob < RocketJob::Job
      include RocketJob::Batch

      self.destroy_on_complete = false

      field :after_batch_ran, type: Mongoid::Boolean, default: false

      after_batch :record_after_batch

      def perform(record)
        record
      end

      private

      def record_after_batch
        self.after_batch_ran = true
      end
    end

    # Its before_slice callback removes records from each slice that it processes, also again when it retries one,
    # which still holds the records as they were uploaded: by their place, the first record of the first slice, such as
    # a header line, also when it then assigns the records that are left, or by their content, each record "skip". Each
    # of `failures`, the name of a record or of a slice callback, raises once, in turn.
    class RemoveInBeforeSliceJob < RocketJob::Job
      include RocketJob::Batch

      self.destroy_on_complete = false

      input_category slice_size: 10
      output_category

      before_slice :remove_records
      after_slice :fail_after_slice

      # Do not try this at home. For quick testing only.
      class << self
        attr_accessor :remove_by, :failures, :processed
      end

      def perform(record)
        fail_once(record)
        self.class.processed << record
        record
      end

      private

      def remove_records
        slice = rocket_job_slice
        case self.class.remove_by
        when "place"
          slice.delete_record(0) if slice.first_record_number == 1
        when "place, then assignment"
          slice.delete_record(0) if slice.first_record_number == 1
          slice.records = slice.map(&:strip)
        else
          while (index = slice.find_index("skip"))
            slice.delete_record(index)
          end
        end
        fail_once("before_slice")
      end

      def fail_after_slice
        fail_once("after_slice")
      end

      def fail_once(name)
        return unless self.class.failures.first == name

        self.class.failures.shift
        raise(ArgumentError, "Failed at #{name}")
      end
    end

    # Its input is the rows of a CSV file, which keep their record numbers in the slice as it is stored, see
    # IOStreams::Slice. Its before_slice callback removes the first row of the first slice by its place, and then
    # assigns the rows that are left in an Array, as lines, or as Hashes with `remove_by` "place, then Hashes", which
    # numbers them by their place.
    class AssignRowsInBeforeSliceJob < RemoveInBeforeSliceJob
      input_category format: :csv, schema: {"fields" => [{"name" => "name"}]}

      def perform(record)
        super(record["name"])
      end

      private

      def remove_records
        slice = rocket_job_slice
        slice.delete_record(0) if slice.first_record_number == 1
        slice.records =
          if self.class.remove_by == "place, then Hashes"
            slice.map { |row| {"name" => row} }
          else
            slice.map(&:strip)
          end
        fail_once("before_slice")
      end
    end

    # Its around_slice callback rescues the exception of the record that `fail_on` names, which leaves the slice done,
    # unless `rescue_with` says otherwise: "wrap" raises another exception for it within its rescue clause, and "raise
    # later" raises another once its rescue clause ended. Its after_slice callback, registered before the around_slice
    # callback, so that it runs once that one returned, raises once `fail_after` is set. Not fields, which a worker
    # reloads, such as once only failed slices are left.
    class RescueRecordInSliceJob < RocketJob::Job
      include RocketJob::Batch

      self.destroy_on_complete = false
      output_category

      attr_accessor :fail_on, :fail_after, :rescue_with

      after_slice :fail_after_slice
      around_slice :rescue_record

      # Returns [Array] the records that #perform processed, in the order that it processed them.
      def processed
        @processed ||= []
      end

      def perform(record)
        processed << record
        raise(ArgumentError, "Failed on #{record}") if record == fail_on

        record
      end

      private

      def rescue_record
        failure = nil
        begin
          yield
        rescue ArgumentError => e
          raise("Wrapped: #{e.message}") if rescue_with == "wrap"

          failure = e
        end
        raise("Raised later: #{failure.message}") if failure && rescue_with == "raise later"
      end

      def fail_after_slice
        raise("Failed after the slice") if fail_after
      end
    end

    describe RocketJob::Batch::Worker do
      before do
        RocketJob::Job.destroy_all
      end

      after do
        RocketJob::Job.destroy_all
      end

      describe "#work" do
        it "passes each Array record of upload_slice to #perform as a whole" do
          job = SimpleJob.new
          job.upload_slice([["Jack", 21], ["Jill", 22]])
          job.save!
          job.perform_now

          assert_equal [["Jack", 21], ["Jill", 22]], job.output.first.to_a
        ensure
          job&.cleanup!
        end

        it "keeps the output of the records processed before a retry that removes them" do
          job      = SimpleJob.new
          failures = 0
          job.upload do |records|
            %w[a b c].each { |record| records << record }
          end
          job.stub(:perform, lambda { |record|
            if record == "b" && failures.zero?
              failures += 1
              raise(ArgumentError, "b")
            end
            record
          }) do
            job.start
            job.rocket_job_work(RocketJob::Worker.new, false)
            slice = job.input.failed.first
            slice.delete_record(0)
            slice.save!

            assert_equal 1, slice.processing_at_record
            job.retry!
            job.rocket_job_work(RocketJob::Worker.new, false)
          end

          assert_predicate job, :completed?
          assert_equal %w[a b c], job.output.flat_map(&:to_a)
        end

        it "calls perform method" do
          job          = SimpleJob.new
          record_count = 24
          upload_and_perform(job)

          assert_predicate job, :completed?, -> { job.as_document.ai }
          assert_equal [:main], job.output_categories.collect(&:name)

          io = StringIO.new
          job.download(io)
          expected = (1..record_count).collect { |i| i }.join("\n") + "\n"

          assert_equal expected, io.string
        end

        it "process multi-record request" do
          lines = 5.times.collect { |i| "line#{i + 1}" }
          job   = SimpleJob.new
          job.upload_slice(lines)

          assert_equal lines.size, job.record_count

          job.perform_now

          assert_equal 0, job.input.failed.count, job.input.to_a.inspect
          assert_equal 0, job.input.queued.count, job.input.to_a.inspect
          assert_predicate job, :completed?

          job.output.each do |slice|
            assert_equal lines, slice.to_a
          end
        end

        it "gives records that are not the lines of a file a record number, without a line number" do
          job = RecordNumberJob.new
          job.upload do |records|
            records << "first"
            records << "second"
          end
          job.stub(:perform, ->(_record) { [job.rocket_job_line_number, SemanticLogger.named_tags.slice(:record, :line)] }) do
            job.perform_now
          end

          assert_equal [[nil, {"record" => 1}], [nil, {"record" => 2}]], job.output.collect(&:to_a).flatten(1)
        end

        it "tags the log entries of each record with the class and id of the job, as job_class and job_id" do
          job = RecordNumberJob.new
          job.upload do |records|
            records << "first"
          end
          job.stub(:perform, ->(_record) { SemanticLogger.named_tags.slice(:job, :job_class, :job_id) }) do
            job.perform_now
          end

          assert_equal [{"job_class" => RecordNumberJob.name, "job_id" => job.id.to_s}], job.output.collect(&:to_a).flatten(1)
        end

        it "process multi-record file with record_counts" do
          file_name = "test/sliced/files/text.txt"
          lines     = []
          File.open(file_name, "rb") do |file|
            file.each_line { |line| lines << line.strip }
          end
          job = RecordNumberJob.new
          job.upload(file_name)

          assert_equal lines.size, job.record_count
          job.perform_now

          assert_equal 0, job.input.failed.count, job.input.to_a.inspect
          assert_equal 0, job.input.queued.count, job.input.to_a.inspect
          assert_predicate job, :completed?

          slice_record_count = 1
          job.output.each do |slice|
            assert_equal slice_record_count, slice.first, slice
            slice_record_count += job.input_category.slice_size
          end
        end

        it "fails the job when a slice fails with a message that is not valid UTF-8" do
          job = InvalidMessageJob.new
          job.upload { |records| records << "r1" }
          job.start
          job.rocket_job_work(RocketJob::Worker.new, false)

          assert_predicate job, :failed?, job.state
          assert_equal :failed, job.input.first.state
          assert_equal "Lookup failed for r1: caf\\xE9", job.input.first.exception.message
        end

        it "fails job on exception" do
          # Allow slices to fail so that the job as a whole is marked
          # as failed when no more queued slices are available
          record_count                  = 74
          job                           = ExceptionJob.new
          job.input_category.slice_size = 10
          job.upload do |records|
            (1..record_count).each { |i| records << i }
          end
          worker = RocketJob::Worker.new
          job.start
          # Do not raise exceptions, process all slices
          job.rocket_job_work(worker, false)

          assert_equal [:main], job.output_categories.collect(&:name)
          assert_predicate job, :failed?

          assert_equal 1, job.input.failed.count, job.input.to_a.inspect
          assert_equal record_count, job.record_count
          assert_equal 0, job.input.queued.count, job.input.to_a.inspect
          assert_predicate job, :failed?, job.state

          assert failed_slice = job.input.first
          assert_equal 1, failed_slice.failure_count
          assert_equal :failed, failed_slice.state
          assert failed_slice.started_at
          assert_nil failed_slice.worker_name

          # Validate exception model on slice
          exception = failed_slice.exception

          assert exception, -> { failed_slice.attributes.ai }
          assert_equal "NoMethodError", exception.class_name
          assert_includes exception.message, "no_method_error_please"
          assert_equal 2, failed_slice.processing_record_number
          assert exception.worker_name
          assert exception.backtrace

          # Requeue failed slices
          job.retry!

          assert_predicate job, :running?, job.state
          assert_equal 0, job.input.failed.count, job.input.to_a.inspect
          assert_equal record_count, job.record_count
          assert_equal 1, job.input.queued.count, job.input.to_a.inspect
          assert_predicate job, :running?, job.state

          assert slice = job.input.first
          assert_equal 1, slice.failure_count
          assert_predicate slice, :queued?
          assert_nil slice.started_at
          assert_nil slice.worker_name
        end

        it "fails persisted job on exception" do
          # Allow slices to fail so that the job as a whole is marked
          # as failed when no more queued slices are available
          record_count                  = 74
          job                           = ExceptionJob.new
          job.input_category.slice_size = 10
          job.upload do |records|
            (1..record_count).each { |i| records << i }
          end
          worker = RocketJob::Worker.new
          job.start!
          # A second worker's copy of the job, read while it was running.
          other_job = ExceptionJob.find(job.id)
          # Do not raise exceptions, process all slices
          job.rocket_job_work(worker, false)

          assert_equal [:main], job.output_categories.collect(&:name)
          assert_predicate job, :failed?, -> { job.ai }

          # As though the second worker had found the job still running, after the first one failed it.
          other_job.stub(:may_fail?, true) do
            # Ensure second call sees the first as failed
            assert other_job.send(:rocket_job_batch_complete?, "blah_worker")
          end

          failed_job = ExceptionJob.find(job.id)

          assert_predicate failed_job, :failed?
          assert_equal 1, failed_job.failure_count
          assert_equal worker.name, failed_job.exception.worker_name

          assert_equal 1, job.input.failed.count, job.input.to_a.inspect
          assert_equal record_count, job.record_count
          assert_equal 0, job.input.queued.count, job.input.to_a.inspect
          assert_predicate job, :failed?, job.state

          assert failed_slice = job.input.first
          assert_equal 1, failed_slice.failure_count
          assert_equal :failed, failed_slice.state
          assert failed_slice.started_at
          assert_nil failed_slice.worker_name

          # Validate exception model on slice
          exception = failed_slice.exception

          assert exception, -> { failed_slice.attributes.ai }
          assert_equal "NoMethodError", exception.class_name
          assert_includes exception.message, "no_method_error_please"
          assert_equal 2, failed_slice.processing_record_number
          assert exception.worker_name
          assert exception.backtrace

          # Requeue failed slices
          job.retry!

          assert_predicate job, :running?, job.state
          assert_equal 0, job.input.failed.count, job.input.to_a.inspect
          assert_equal record_count, job.record_count
          assert_equal 1, job.input.queued.count, job.input.to_a.inspect
          assert_predicate job, :running?, job.state

          assert slice = job.input.first
          assert_equal 1, slice.failure_count
          assert_predicate slice, :queued?
          assert_nil slice.started_at
          assert_nil slice.worker_name
        end

        it "fails the job when before_batch raises an exception" do
          job = BadBeforeBatchJob.new
          upload_and_perform(job)

          assert_predicate job, :failed?, -> { job.as_document.ai }
        end

        it "fails the job when after_batch raises an exception" do
          job = BadAfterBatchJob.new
          upload_and_perform(job)

          assert_predicate job, :failed?, -> { job.as_document.ai }
        end

        describe "retry handling with no output categories" do
          it "processes all records without retry" do
            NoOutputRetryJob.clear_processed_records
            job          = NoOutputRetryJob.new
            record_count = 24
            upload_and_perform(job, record_count: record_count)

            assert_predicate job, :completed?, -> { job.as_document.ai }

            expected = (1..record_count).to_a

            assert_equal expected, NoOutputRetryJob.processed_records
          end

          it "skips processed records in failed first slice" do
            NoOutputRetryJob.clear_processed_records
            job          = NoOutputRetryJob.new(exception_record: 3)
            record_count = 24
            upload_and_perform(job, record_count: record_count)

            assert_predicate job, :failed?, -> { job.as_document.ai }
            assert_equal "ArgumentError", job.input.first.exception.class_name

            expected = (1..2).to_a + (6..record_count).to_a

            assert_equal expected, NoOutputRetryJob.processed_records
            NoOutputRetryJob.clear_processed_records

            # Allow job to continue processing
            job.exception_record = nil
            job.retry
            job.perform_now

            assert_predicate job, :completed?, -> { job.as_document.ai }

            # Only the remaining records on the failed slice need to be processed on retry
            expected = (3..5).to_a

            assert_equal expected, NoOutputRetryJob.processed_records
          end

          it "skips processed records in failed last slice" do
            NoOutputRetryJob.clear_processed_records
            job          = NoOutputRetryJob.new(exception_record: 24)
            record_count = 24
            upload_and_perform(job, record_count: record_count)

            assert_predicate job, :failed?, -> { job.as_document.ai }
            assert_equal "ArgumentError", job.input.first.exception.class_name

            expected = (1..23).to_a

            assert_equal expected, NoOutputRetryJob.processed_records
            NoOutputRetryJob.clear_processed_records

            # Allow job to continue processing
            job.exception_record = nil
            job.retry
            job.perform_now

            assert_predicate job, :completed?, -> { job.as_document.ai }

            # Only the remaining records on the failed slice need to be processed on retry
            expected = [24]

            assert_equal expected, NoOutputRetryJob.processed_records
          end
        end

        describe "retry handling with output categories" do
          it "processes all records without retry" do
            WithOutputRetryJob.clear_processed_records
            job          = WithOutputRetryJob.new
            record_count = 24
            upload_and_perform(job, record_count: record_count)

            assert_predicate job, :completed?, -> { job.as_document.ai }

            expected = (1..record_count).to_a

            assert_equal expected, WithOutputRetryJob.processed_records

            io = StringIO.new
            job.download(io)
            expected = (1..record_count).collect { |i| i }.join("\n") + "\n"

            assert_equal expected, io.string
          end

          it "skips processed records in failed first slice" do
            WithOutputRetryJob.clear_processed_records
            job          = WithOutputRetryJob.new(exception_record: 3)
            record_count = 24
            upload_and_perform(job, record_count: record_count)

            assert_predicate job, :failed?, -> { job.as_document.ai }
            assert_equal "ArgumentError", job.input.first.exception.class_name

            expected = (1..2).to_a + (6..record_count).to_a

            assert_equal expected, WithOutputRetryJob.processed_records
            WithOutputRetryJob.clear_processed_records

            # Allow job to continue processing
            job.exception_record = nil
            job.retry
            job.perform_now

            assert_predicate job, :completed?, -> { job.as_document.ai }

            # Only the remaining records on the failed slice need to be processed on retry
            expected = (3..5).to_a

            assert_equal expected, WithOutputRetryJob.processed_records

            io = StringIO.new
            job.download(io)
            expected = (1..record_count).collect { |i| i }.join("\n") + "\n"

            assert_equal expected, io.string
          end

          it "skips processed records in failed last slice" do
            WithOutputRetryJob.clear_processed_records
            job          = WithOutputRetryJob.new(exception_record: 24)
            record_count = 24
            upload_and_perform(job, record_count: record_count)

            assert_predicate job, :failed?, -> { job.as_document.ai }
            assert_equal "ArgumentError", job.input.first.exception.class_name

            expected = (1..23).to_a

            assert_equal expected, WithOutputRetryJob.processed_records
            WithOutputRetryJob.clear_processed_records

            # Allow job to continue processing
            job.exception_record = nil
            job.retry
            job.perform_now

            assert_predicate job, :completed?, -> { job.as_document.ai }

            # Only the remaining records on the failed slice need to be processed on retry
            expected = [24]

            assert_equal expected, WithOutputRetryJob.processed_records

            io = StringIO.new
            job.download(io)
            expected = (1..record_count).collect { |i| i }.join("\n") + "\n"

            assert_equal expected, io.string
          end

          it "processes again the records whose output could not be stored" do
            WithOutputRetryJob.clear_processed_records
            job = WithOutputRetryJob.new
            job.upload { |records| (1..5).each { |i| records << i } }
            job.start
            job.output.stub(:insert, ->(*) { raise(Mongo::Error::SocketError, "connection lost") }) do
              job.rocket_job_work(RocketJob::Worker.new, false)
            end

            assert_predicate job, :failed?, -> { job.as_document.ai }
            assert_nil job.input.first.processing_at_record

            job.retry!
            job.rocket_job_work(RocketJob::Worker.new, false)

            assert_predicate job, :completed?, -> { job.as_document.ai }
            assert_equal (1..5).to_a, job.output.flat_map(&:to_a)
          end

          it "processes again the records of a retry whose output could not be added to that of the earlier attempt" do
            WithOutputRetryJob.clear_processed_records
            job = WithOutputRetryJob.new(exception_record: 3)
            job.upload { |records| (1..5).each { |i| records << i } }
            job.start
            job.rocket_job_work(RocketJob::Worker.new, false)
            job.exception_record = nil
            job.retry!
            job.output.stub(:append, ->(*) { raise(Mongo::Error::SocketError, "connection lost") }) do
              job.rocket_job_work(RocketJob::Worker.new, false)
            end

            assert_predicate job, :failed?, -> { job.as_document.ai }
            assert_equal 3, job.input.first.processing_at_record

            job.retry!
            job.rocket_job_work(RocketJob::Worker.new, false)

            assert_predicate job, :completed?, -> { job.as_document.ai }
            assert_equal (1..5).to_a, job.output.flat_map(&:to_a)
          end

          it "replaces the output that an earlier attempt stored, when the slice is processed again from its first record" do
            WithOutputRetryJob.clear_processed_records
            job = WithOutputRetryJob.new
            job.upload { |records| (1..5).each { |i| records << i } }
            # An earlier attempt stored the output of the records before the one that failed, and stopped before the
            # slice was failed, such as when its server died, so that the slice is processed again from its first record.
            job.output.insert([1, 2], job.input.first)
            job.start
            job.rocket_job_work(RocketJob::Worker.new, false)

            assert_predicate job, :completed?, -> { job.as_document.ai }
            assert_equal (1..5).to_a, job.output.flat_map(&:to_a)
          end

          it "skips processed records in failed last slice of multiple categories" do
            MultipleOutputRetryJob.clear_processed_records
            job          = MultipleOutputRetryJob.new(exception_record: 24)
            record_count = 24
            upload_and_perform(job, record_count: record_count)

            assert_predicate job, :failed?, -> { job.as_document.ai }
            assert_equal "ArgumentError", job.input.first.exception.class_name

            expected = (1..23).to_a

            assert_equal expected, MultipleOutputRetryJob.processed_records
            MultipleOutputRetryJob.clear_processed_records

            # Allow job to continue processing
            job.exception_record = nil
            job.retry
            job.perform_now

            assert_predicate job, :completed?, -> { job.as_document.ai }

            # Only the remaining records on the failed slice need to be processed on retry
            expected = [24]

            assert_equal expected, MultipleOutputRetryJob.processed_records

            io = StringIO.new
            job.download(io)
            expected = (1..record_count).collect { |i| i }.join("\n") + "\n"

            assert_equal expected, io.string

            io = StringIO.new
            job.download(io, category: :even)
            expected = (1..record_count).collect { |i| i if i.even? }.compact.join("\n") + "\n"

            assert_equal expected, io.string

            io = StringIO.new
            job.download(io, category: :odd)
            expected = (1..record_count).collect { |i| i unless i.even? }.compact.join("\n") + "\n"

            assert_equal expected, io.string
          end
        end

        describe "a before_slice callback that stops the job" do
          let(:job) do
            job = StopInBeforeSliceJob.new
            job.upload { |records| %w[a b c].each { |record| records << record } }
            job.start!
            job
          end

          let(:worker) { RocketJob::Worker.new }

          # Asserts that every slice of the job is queued, without a worker, as before a worker claimed it, and unchanged.
          def assert_slices_queued(job)
            assert_equal({"queued" => 3}, job.slices_left)
            job.input.each do |slice|
              assert_nil slice.worker_name
              assert_nil slice.started_at
              assert_nil slice.exception
              assert_nil slice.failure_count
            end
          end

          it "gives the slice back when the job is paused, and stops working on the job, which completes once resumed" do
            job.stop_with = "pause"

            refute job.rocket_job_work(worker, false), "Looks for other work at once"
            assert_predicate job, :paused?
            assert_equal 1, job.before_slice_calls, "Claims no slice once the job is paused"
            assert_equal 0, job.later_before_slice_calls, "Skips the before_slice callbacks after the one that paused it"
            assert_slices_queued(job)
            assert_nil job.rocket_job_slice

            job.resume!
            job.rocket_job_work(worker, false)

            assert_predicate job, :completed?, -> { job.as_document.ai }
            assert_equal 3, job.later_before_slice_calls
            assert_equal %w[a b c], job.output.flat_map(&:to_a)
          end

          it "gives the slice back when the job fails, and stops working on the job, which completes once retried" do
            job.stop_with = "fail"

            refute job.rocket_job_work(worker, false), "Looks for other work at once"
            assert_predicate job, :failed?
            assert_equal 1, job.before_slice_calls, "Claims no slice once the job failed"
            assert_slices_queued(job)

            job.retry!
            job.rocket_job_work(worker, false)

            assert_predicate job, :completed?, -> { job.as_document.ai }
            assert_equal %w[a b c], job.output.flat_map(&:to_a)
          end

          it "gives back only its own slice, rather than the slices of a worker on a server named as it is" do
            other = job.input.last
            other.set(state: :running, worker_name: "rj:1:0", started_at: Time.now)
            job.stop_with = "pause"

            refute job.rocket_job_work(RocketJob::Worker.new(id: 1, server_name: "rj"), false)
            other.reload

            assert_predicate other, :running?
            assert_equal "rj:1:0", other.worker_name
            assert_equal({"queued" => 2, "running" => 1}, job.slices_left)
          end

          it "does not give back its slice once another worker claimed it, such as once its server was a zombie" do
            job.stop_with = "pause"
            # Before the callback pauses the job, another server destroys this worker's server as a zombie, which
            # requeues its slices, and a worker of that server claims this slice.
            job.before_stop = lambda do
              job.input.requeue_running("rj")
              job.input.next_slice("other:0")
            end

            refute job.rocket_job_work(RocketJob::Worker.new(id: 1, server_name: "rj"), false)
            slice = job.input.first

            assert_predicate slice, :running?
            assert_equal "other:0", slice.worker_name
          end

          it "keeps no slice when the job is aborted" do
            job.stop_with = "abort"

            refute job.rocket_job_work(worker, false), "Looks for other work at once"
            assert_predicate job, :aborted?
            assert_equal 0, job.input.count
          end
        end

        describe "a before_slice callback that removes records, which it removes again when the slice is retried" do
          # Works on the supplied job, which removes records the supplied way, retrying it after each of the supplied
          # failures, and asserts that it processed each record that is left once, whose output holds each result once.
          def assert_each_record_once(job, remove_by, failures)
            job.class.remove_by = remove_by
            job.class.failures  = failures.dup
            job.class.processed = []
            job.save!
            job.start!
            failures.size.succ.times do
              job.retry! if job.failed?
              job.rocket_job_work(RocketJob::Worker.new, false)
            end

            assert_predicate job, :completed?, -> { job.as_document.ai }
            assert_empty job.class.failures
            assert_equal %w[a b c d], job.class.processed
            assert_equal %w[a b c d], job.output.flat_map(&:to_a)
          end

          failure_sequences = [%w[a], %w[b], %w[c], %w[d], %w[after_slice], %w[before_slice], %w[c before_slice]]

          {
            "place"                  => %w[header a b c d],
            "place, then assignment" => %w[header a b c d],
            "content"                => %w[a skip b c skip d]
          }.each_pair do |remove_by, records|
            failure_sequences.each do |failures|
              it "by #{remove_by}, processes each other record once, after failing at #{failures.join(', then at ')}" do
                job = RemoveInBeforeSliceJob.new
                job.upload { |writer| records.each { |record| writer << record } }

                assert_each_record_once(job, remove_by, failures)
              end
            end
          end

          ["place, then lines", "place, then Hashes"].each do |remove_by|
            failure_sequences.each do |failures|
              it "from the rows of a file, by #{remove_by}, processes each other row once, after failing at " \
                 "#{failures.join(', then at ')}" do
                job = AssignRowsInBeforeSliceJob.new
                job.upload(StringIO.new("name\nheader\na\nb\nc\nd\n"), file_name: "names.csv")

                assert_kind_of IOStreams::Slice, job.input.first.records
                assert_each_record_once(job, remove_by, failures)
              end
            end
          end
        end

        describe "a slice callback that rescues the exception of a record" do
          let(:job) do
            job = RescueRecordInSliceJob.new
            job.upload { |records| %w[a b c].each { |record| records << record } }
            job.start!
            job
          end

          let(:worker) { RocketJob::Worker.new }

          # Fails the slice of the job's records, then retries it once its records no longer fail, and asserts that the
          # slice failed with the supplied message, at the supplied failed record.
          def fail_and_retry(job, worker, message:, failed_record:)
            job.fail_on = "b"
            job.rocket_job_work(worker, false)

            assert_predicate job, :failed?, -> { job.as_document.ai }
            slice = job.input.first

            assert_equal message, slice.exception.message
            if failed_record
              assert_equal failed_record, slice.failed_record
            else
              assert_nil slice.failed_record, "Has no failed record, as once every record is processed"
            end

            assert_equal %w[a b], job.processed

            job.fail_on    = nil
            job.fail_after = false
            job.retry!
            job.rocket_job_work(worker, false)

            assert_predicate job, :completed?, -> { job.as_document.ai }
          end

          it "completes the slice, without the records after the one whose exception it rescued" do
            job.fail_on = "b"
            job.rocket_job_work(worker, false)

            assert_predicate job, :completed?, -> { job.as_document.ai }
            assert_equal %w[a b], job.processed
            assert_equal %w[a], job.output.flat_map(&:to_a)
          end

          it "processes none of its records again once it failed after the callback that rescued the exception returned" do
            job.fail_after = true

            fail_and_retry(job, worker, message: "Failed after the slice", failed_record: nil)

            assert_equal %w[a b], job.processed, "Processes none of the records of the slice that was done"
            assert_equal %w[a], job.output.flat_map(&:to_a)
          end

          it "processes none of its records again once the callback raised another exception after its rescue clause ended" do
            job.rescue_with = "raise later"

            fail_and_retry(job, worker, message: "Raised later: Failed on b", failed_record: nil)

            assert_equal %w[a b], job.processed
            assert_equal %w[a], job.output.flat_map(&:to_a)
          end

          it "fails at the record whose exception the callback wrapped, and resumes at it once retried" do
            job.rescue_with = "wrap"
            job.fail_after  = true

            fail_and_retry(job, worker, message: "Wrapped: Failed on b", failed_record: "b")

            assert_equal %w[a b b c], job.processed
            assert_equal %w[a b c], job.output.flat_map(&:to_a)
          end
        end

        describe "slice callbacks that halt before the records of the slice are processed" do
          # Two slices: a and b, then c.
          let(:job) do
            job = HaltInSliceJob.new
            job.upload { |records| %w[a b c].each { |record| records << record } }
            job.start!
            job
          end

          let(:worker) { RocketJob::Worker.new }

          # Asserts that the first slice of the job, whose callbacks halt, fails, with its records, and writes no output,
          # that the job fails, as it does once only failed slices are left, and that its retry processes each record
          # once.
          def assert_halted_slice_fails(job, worker)
            refute job.rocket_job_work(worker, false), "Looks for other work at once"

            assert_predicate job, :failed?, -> { job.as_document.ai }
            assert_equal "1 slices failed to process", job.exception.message
            assert_equal({"failed" => 1}, job.slices_left)

            slice = job.input.first

            assert_equal %w[a b], slice.to_a
            assert_equal 1, slice.failure_count
            assert_equal "RocketJob::Batch::Worker::SliceHalted", slice.exception.class_name
            assert_equal "A slice callback halted the slice before its records were processed, such as with " \
                         "throw(:abort) in a before_slice callback, or an around_slice callback that did not yield",
                         slice.exception.message
            assert_equal %w[c], job.output.flat_map(&:to_a), "Writes no output for the slice that halted"
            assert_equal %w[c], job.processed

            job.retry!
            job.rocket_job_work(worker, false)

            assert_predicate job, :completed?, -> { job.as_document.ai }
            assert_equal %w[c a b], job.processed, "Processes each record once"
            assert_equal %w[a b c], job.output.flat_map(&:to_a)
          end

          it "fails the slice whose before_slice callback threw :abort, and processes it once the job is retried" do
            job.halt_with = "abort"

            assert_halted_slice_fails(job, worker)
          end

          it "fails the slice whose around_slice callback did not yield, and processes it once the job is retried" do
            job.halt_with = "skip"

            assert_halted_slice_fails(job, worker)
          end

          it "runs the after_slice callbacks of a slice whose before_slice callback halted once its records are processed" do
            job.halt_with = "abort"
            job.rocket_job_work(worker, false)

            assert_equal 1, job.after_slice_calls, "Runs them only for the slice that was processed"

            job.retry!
            job.rocket_job_work(worker, false)

            assert_predicate job, :completed?, -> { job.as_document.ai }
            assert_equal 2, job.after_slice_calls
          end

          it "gives back the slice, unchanged, whose before_slice callback paused the job before it halted" do
            job.halt_with = "pause"

            refute job.rocket_job_work(worker, false), "Looks for other work at once"
            assert_predicate job, :paused?
            assert_equal({"queued" => 2}, job.slices_left)

            slice = job.input.first

            assert_equal %w[a b], slice.to_a
            assert_nil slice.worker_name
            assert_nil slice.started_at
            assert_nil slice.exception
            assert_nil slice.failure_count
            assert_equal 0, job.output.count
            assert_empty job.processed

            job.resume!
            job.rocket_job_work(worker, false)

            assert_predicate job, :completed?, -> { job.as_document.ai }
            assert_equal %w[a b c], job.processed
            assert_equal %w[a b c], job.output.flat_map(&:to_a)
          end

          it "gives back the slice, unprocessed, whose around_slice callback paused the job and still yielded" do
            job.halt_with = "pause_and_yield"

            refute job.rocket_job_work(worker, false), "Looks for other work at once"
            assert_predicate job, :paused?
            assert_equal({"queued" => 2}, job.slices_left)
            assert_empty job.processed
            assert_equal 0, job.inner_before_slice_calls, "Skips the before_slice callbacks within it"
            assert_equal 0, job.after_slice_calls, "Skips the after_slice callbacks of the slice that was not processed"
            assert_equal 0, job.output.count

            job.resume!
            job.rocket_job_work(worker, false)

            assert_predicate job, :completed?, -> { job.as_document.ai }
            assert_equal %w[a b c], job.processed
            assert_equal 2, job.inner_before_slice_calls
            assert_equal 2, job.after_slice_calls
            assert_equal %w[a b c], job.output.flat_map(&:to_a)
          end
        end
      end

      describe "#output_categories" do
        it "collects results" do
          record_count = 1024
          job          = CategoryJob.new
          job.upload do |records|
            (1..record_count).each { |i| records << i }
          end
          job.perform_now

          assert_predicate job, :completed?, job.attributes.ai
          assert_equal %i[main odd even], job.output_categories.collect(&:name)

          io = StringIO.new
          job.download(io)
          expected_evens = (1..(record_count / 2)).collect { |i| i * 2 }.join("\n") + "\n"

          assert_equal expected_evens, io.string

          io = StringIO.new
          job.download(io, category: :odd)
          expected_odds = (0..((record_count / 2) - 1)).collect { |i| (i * 2) + 1 }.join("\n") + "\n"

          assert_equal expected_odds, io.string
        end

        it "fails on an unregistered category" do
          record_count = 24
          job          = BadCategoryJob.new
          job.upload do |records|
            (1..record_count).each { |i| records << i }
          end
          error = assert_raises(ArgumentError) do
            job.perform_now
          end

          assert_equal "Unknown Output Category: :bad. Registered categories: main,odd,even", error.message

          # Since it ran inline above, the exception is re-raised preventing the job from completing
          # Complete remainder of job
          job.perform_now

          assert_predicate job, :failed?, job.status.ai
          assert_equal 1, job.input.failed.count, job.input.to_a.inspect

          assert failed_slice = job.input.first
          assert_predicate failed_slice, :failed?, failed_slice
          assert_equal 1, failed_slice.failure_count
          assert failed_slice.started_at
          assert_nil failed_slice.worker_name

          # Validate exception model on slice
          assert exception = failed_slice.exception
          assert_equal "ArgumentError", exception.class_name, exception
          assert_equal "Unknown Output Category: :bad. Registered categories: main,odd,even", exception.message
          assert exception.worker_name
          assert exception.backtrace
        end
      end

      describe "#rocket_job_batch_callbacks" do
        it "runs the after_batch callbacks of a job in the after sub-state, and completes it" do
          job = AfterBatchJob.create!(state: :running, sub_state: :after, record_count: 0, started_at: Time.now)
          job.send(:rocket_job_batch_callbacks, RocketJob::Worker.new)

          assert job.after_batch_ran
          assert_predicate job, :completed?
        end
      end

      describe "#rocket_job_active_workers" do
        let(:worker) { RocketJob::Worker.new(server_name: "worker1:123", id: 1) }
        let(:worker2) { RocketJob::Worker.new(server_name: "worker1:5673", id: 1) }
        let(:worker3) { RocketJob::Worker.new(server_name: "worker1:5673", id: 2) }

        let(:loaded_job) do
          job                           = SimpleJob.new(worker_name: worker.name, state: :running, sub_state: :processing, started_at: 1.minute.ago)
          job.input_category.slice_size = 2
          job.upload do |stream|
            10.times { |i| stream << "line#{i + 1}" }
          end
          job.save!

          assert_equal 5, job.input.count
          job
        end

        it "should return empty hash for no active jobs" do
          assert_equal([], SimpleJob.create!.rocket_job_active_workers)
        end

        it "should return active workers in :before state" do
          assert job = SimpleJob.new(worker_name: worker.name, state: :running, sub_state: :before, started_at: 1.minute.ago)
          assert_equal :before, job.sub_state

          assert active = job.rocket_job_active_workers
          assert_equal 1, active.size
          assert active_worker = active.first
          assert_equal job.id, active_worker.job.id
          assert_equal worker.name, active_worker.name
          assert_equal job.started_at, active_worker.started_at
          assert active_worker.duration_s
          assert active_worker.duration
        end

        it "should return active workers while :processing" do
          assert slice1 = loaded_job.input.next_slice(worker.name)
          assert slice2 = loaded_job.input.next_slice(worker2.name)
          assert slice3 = loaded_job.input.next_slice(worker3.name)

          assert active = loaded_job.rocket_job_active_workers
          assert_equal 3, active.size, -> { active.ai }

          assert active_worker = active.first
          assert_equal loaded_job.id, active_worker.job.id
          assert_equal worker.name, active_worker.name
          assert_equal slice1.started_at, active_worker.started_at
          assert active_worker.duration_s
          assert active_worker.duration

          assert active_worker = active.second
          assert_equal loaded_job.id, active_worker.job.id
          assert_equal worker2.name, active_worker.name
          assert_equal slice2.started_at, active_worker.started_at
          assert active_worker.duration_s
          assert active_worker.duration

          assert active_worker = active.last
          assert_equal loaded_job.id, active_worker.job.id
          assert_equal worker3.name, active_worker.name
          assert_equal slice3.started_at, active_worker.started_at
          assert active_worker.duration_s
          assert active_worker.duration
        end
      end

      def upload_and_perform(job, record_count: 24)
        job.upload do |records|
          (1..record_count).each { |i| records << i }
        end
        worker = RocketJob::Worker.new
        job.start
        job.rocket_job_work(worker, false)
        job.perform_now
      end
    end
  end
end

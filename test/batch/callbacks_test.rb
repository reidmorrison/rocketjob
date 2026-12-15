require_relative "../test_helper"

module Batch
  class CallbacksTest < Minitest::Test
    # This job adds each callback as they run into an array
    class BatchSlicesJob < RocketJob::Job
      include RocketJob::Batch

      field :call_list, type: Array, default: []

      before_slice do
        call_list << "before_slice_block"
      end

      after_slice do
        call_list << "after_slice_block"
      end

      around_slice do |_job, block|
        call_list << "around_slice_block_before"
        block.call
        call_list << "around_slice_block_after"
      end

      before_slice :before_slice_method

      around_slice :around_slice_method

      after_slice :after_slice_method

      def perform(record)
        call_list << "perform#{record}"
      end

      private

      def before_slice_method
        call_list << "before_slice_method"
      end

      def around_slice_method
        call_list << "around_slice_method_before"
        yield
        call_list << "around_slice_method_after"
      end

      def after_slice_method
        call_list << "after_slice_method"
      end
    end

    # Its after_slice callbacks run as their options say.
    class ConditionalAfterSliceJob < RocketJob::Job
      include RocketJob::Batch

      field :call_list, type: Array, default: []

      # Options that can be shared, such as by a constant, which after_slice must not change.
      UNLESS_RUN_AFTER_SLICE = {unless: :run_after_slice?}.freeze

      after_slice :after_slice_if, if: :run_after_slice?
      after_slice :after_slice_unless, UNLESS_RUN_AFTER_SLICE
      after_slice(if: -> { call_list.any? }) { call_list << "after_slice_block" }

      def perform(record)
        call_list << "perform#{record}"
      end

      private

      def run_after_slice?
        false
      end

      def after_slice_if
        call_list << "after_slice_if"
      end

      def after_slice_unless
        call_list << "after_slice_unless"
      end
    end

    # This job adds each callback as they run into an array
    class BatchCallbacksJob < RocketJob::Job
      include RocketJob::Batch

      field :call_list, type: Array, default: []

      before_batch do
        call_list << "before_batch_block"
      end

      after_batch do
        call_list << "after_batch_block"
      end

      before_batch :before_batch_method
      before_batch :before_batch_method2

      after_batch :after_batch_method
      after_batch :after_batch_method2

      def perform(record)
        call_list << "perform#{record}"
      end

      private

      def before_batch_method
        call_list << "before_batch_method"
      end

      def after_batch_method
        call_list << "after_batch_method"
      end

      def before_batch_method2
        call_list << "before_batch_method2"
      end

      def after_batch_method2
        call_list << "after_batch_method2"
      end
    end

    describe RocketJob::Batch::Callbacks do
      after do
        @job.destroy if @job && !@job.new_record?
      end

      describe "slice callbacks" do
        it "runs them in the right order" do
          records                        = 7
          @job                           = BatchSlicesJob.new
          @job.input_category.slice_size = 5
          @job.upload do |stream|
            records.times.each { |i| stream << i }
          end
          @job.perform_now

          assert_predicate @job, :completed?, @job.attributes.ai
          performs = records.times.collect { |i| "perform#{i}" }
          befores  = %w[before_slice_block around_slice_block_before before_slice_method around_slice_method_before]
          afters   = %w[after_slice_method around_slice_method_after around_slice_block_after after_slice_block]
          expected = befores + performs[0..4] + afters + befores + performs[5..] + afters

          assert_equal expected, @job.call_list, "Sequence of slice callbacks is incorrect"
        end

        it "runs an after_slice callback as its options say, once the records of the slice are processed, and keeps them" do
          @job = ConditionalAfterSliceJob.new
          @job.upload { |stream| stream << 1 }
          @job.perform_now

          assert_predicate @job, :completed?, @job.attributes.ai
          assert_equal %w[perform1 after_slice_block after_slice_unless], @job.call_list
          assert_equal({unless: :run_after_slice?}, ConditionalAfterSliceJob::UNLESS_RUN_AFTER_SLICE)
        end
      end

      describe "batch callbacks" do
        it "runs them in the right order" do
          records                        = 7
          @job                           = BatchCallbacksJob.new
          @job.input_category.slice_size = 5
          @job.upload do |stream|
            records.times.each { |i| stream << i }
          end
          @job.perform_now

          assert_predicate @job, :completed?, @job.attributes.ai
          performs = records.times.collect { |i| "perform#{i}" }
          befores  = %w[before_batch_block before_batch_method before_batch_method2]
          afters   = %w[after_batch_method2 after_batch_method after_batch_block]
          expected = befores + performs + afters

          assert_equal expected, @job.call_list, "Sequence of batch callbacks is incorrect"
        end
      end
    end
  end
end

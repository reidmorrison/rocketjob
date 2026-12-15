require "active_support/concern"

module RocketJob
  module Batch
    module Callbacks
      extend ActiveSupport::Concern
      include ActiveSupport::Callbacks

      # Halts the slice callbacks after a before_slice callback that throws :abort, as ActiveSupport does, or that stops
      # the job, such as with `pause!` or `fail!`, whose slice is then given back, see
      # Batch::Worker#rocket_job_process_slice, so that the callbacks after it do not run either. Once the job stopped,
      # such as within an around_slice callback that stopped it and still yielded, it halts them before the next
      # before_slice callback runs.
      SLICE_TERMINATOR = lambda do |job, result_lambda|
        next true unless job.running?

        halted = true
        catch(:abort) do
          result_lambda.call
          halted = false
        end
        halted || !job.running?
      end

      # Whether the slice callbacks processed the records of the slice, as the worker answers, see
      # Batch::Worker#rocket_job_process_slice: false when they did not, such as once an around_slice callback stopped
      # the job and still yielded.
      SLICE_PROCESSED = ActiveSupport::Callbacks::Conditionals::Value.new { |processed| processed != false }

      included do
        # A before_slice callback that halts the callbacks, such as with `throw(:abort)`, or stops the job, skips the
        # callbacks after it and the after_slice callbacks, as an exception in it does, since the records of the slice
        # are not processed, see Batch::Worker#rocket_job_process_slice: they run once the slice is processed. An
        # around_slice callback that does not yield skips only the callbacks within it: an after_slice callback
        # registered before it still runs.
        define_callbacks :slice, skip_after_callbacks_if_terminated: true, terminator: SLICE_TERMINATOR

        def self.before_slice(*filters, &blk)
          set_callback(:slice, :before, *filters, &blk)
        end

        # Runs the callback once the records of each slice are processed, see SLICE_PROCESSED, and as the options say,
        # which it leaves as they are, since they can be shared, or frozen.
        def self.after_slice(*filters, &blk)
          options      = filters.extract_options!.dup
          options[:if] = Array(options[:if]) + [SLICE_PROCESSED]
          set_callback(:slice, :after, *filters, options, &blk)
        end

        def self.around_slice(*filters, &blk)
          set_callback(:slice, :around, *filters, &blk)
        end

        # before_batch and after_batch are called asynchronously.
        # around_batch is not supported.
        define_callbacks :before_batch
        define_callbacks :after_batch

        def self.before_batch(*filters, &blk)
          set_callback(:before_batch, :before, *filters, &blk)
        end

        def self.after_batch(*filters, &blk)
          set_callback(:after_batch, :after, *filters, &blk)
        end
      end
    end
  end
end

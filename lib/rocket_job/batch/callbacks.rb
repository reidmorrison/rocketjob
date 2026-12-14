require "active_support/concern"

module RocketJob
  module Batch
    module Callbacks
      extend ActiveSupport::Concern
      include ActiveSupport::Callbacks

      included do
        # A before_slice callback that halts the callbacks, such as with `throw(:abort)`, skips the after_slice callbacks,
        # as an exception in it does, since the records of the slice are not processed, see
        # Batch::Worker#rocket_job_process_slice: they run once the slice is processed. An around_slice callback that does
        # not yield skips only the callbacks within it: an after_slice callback registered before it still runs.
        define_callbacks :slice, skip_after_callbacks_if_terminated: true

        def self.before_slice(*filters, &blk)
          set_callback(:slice, :before, *filters, &blk)
        end

        def self.after_slice(*filters, &blk)
          set_callback(:slice, :after, *filters, &blk)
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

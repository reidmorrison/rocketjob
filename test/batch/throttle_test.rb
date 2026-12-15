require_relative "../test_helper"

module Batch
  class ThrottleTest < Minitest::Test
    class ThrottleJob < RocketJob::Job
      include RocketJob::Batch

      # Only allow one to be processed at a time
      self.throttle_running_jobs    = 1
      self.throttle_running_workers = 1

      input_category slice_size: 1

      def perform(record)
        record
      end
    end

    class ThrottleGroupJob < RocketJob::Job
      include RocketJob::Batch

      # Only allow one to be processed at a time
      self.throttle_running_jobs    = 1
      self.throttle_running_workers = 1
      self.throttle_group           = "only_one"

      input_category slice_size: 1

      def perform(record)
        record
      end
    end

    class ThrottleGroupOtherJob < RocketJob::Job
      include RocketJob::Batch

      # Only allow one to be processed at a time
      self.throttle_running_jobs    = 1
      self.throttle_running_workers = 1
      self.throttle_group           = "only_one"

      input_category slice_size: 1

      def perform(record)
        record
      end
    end

    # Its batch throttle is always exceeded, and its filter, its description, or the save of its description, as
    # `raise_in` names, tries to claim the slice that the throttle saw for another worker, which it can only once the
    # slice is back in the queue, then raises.
    class RaisingThrottleJob < RocketJob::Job
      include RocketJob::Batch

      self.destroy_on_complete = false

      input_category slice_size: 1

      field :raise_in, type: String

      define_batch_throttle :always_exceeded?,
                            filter:      :claim_and_raise_in_filter,
                            description: ->(job, _slice) { job.claim_and_raise("description") || "Always exceeded" }

      # Returns [RocketJob::Sliced::Slice|nil] the slice that another worker claimed while the throttle ran.
      attr_reader :claimed_by_other

      def perform(record)
        record
      end

      # Claims the slice for another worker, if it can, then raises, when `raise_in` names the supplied part.
      def claim_and_raise(part)
        return unless raise_in == part

        @claimed_by_other = input.next_slice("other:0")
        raise(ArgumentError, "The #{part} of the throttle failed")
      end

      # Saves the description of the throttle, unless `raise_in` names the save of the description.
      def rocket_job_set_throttled(reason)
        claim_and_raise("save of the description")
        super
      end

      private

      def always_exceeded?(_slice)
        true
      end

      def claim_and_raise_in_filter(_slice)
        claim_and_raise("filter")
        {:id.nin => [id]}
      end
    end

    # Its batch throttle is always exceeded, and its filter is nil, or false once `false_filter` is set, so that it
    # throttles nothing. Records the slices that `#perform` processed.
    class NilFilterThrottleJob < RocketJob::Job
      include RocketJob::Batch

      self.destroy_on_complete = false
      input_category slice_size: 1
      output_category

      field :false_filter, type: Mongoid::Boolean, default: false

      define_batch_throttle :always_exceeded?, filter: :no_filter

      def perform(record)
        record
      end

      private

      def always_exceeded?(_slice)
        true
      end

      def no_filter(_slice)
        false_filter ? false : nil
      end
    end

    describe RocketJob::Batch::Throttle do
      before do
        skip("Throttle tests fail intermittently on Travis CI") if ENV["TRAVIS"]
        RocketJob::Job.destroy_all
      end

      after do
        RocketJob::Job.destroy_all
      end

      let(:job) do
        job = ThrottleJob.new
        job.upload do |stream|
          stream << "first"
          stream << "second"
        end
        job.save!

        assert_equal 2, job.input.count
        job
      end

      let(:worker) { RocketJob::Worker.new }

      describe ".batch_throttle?" do
        it "defines the running slices throttle" do
          assert ThrottleJob.batch_throttle?(:throttle_running_workers_exceeded?), ThrottleJob.rocket_job_batch_throttles
          refute ThrottleJob.batch_throttle?(:blah?), ThrottleJob.rocket_job_batch_throttles
        end
      end

      describe ".undefine_batch_throttle" do
        it "undefines the running jobs throttle" do
          assert ThrottleJob.batch_throttle?(:throttle_running_workers_exceeded?), ThrottleJob.rocket_job_batch_throttles
          ThrottleJob.undefine_batch_throttle(:throttle_running_workers_exceeded?)

          refute ThrottleJob.batch_throttle?(:throttle_running_workers_exceeded?), ThrottleJob.rocket_job_batch_throttles
          ThrottleJob.define_batch_throttle(:throttle_running_workers_exceeded?)

          assert ThrottleJob.batch_throttle?(:throttle_running_workers_exceeded?), ThrottleJob.rocket_job_batch_throttles
        end

        it "keeps the throttle of the parent class" do
          child = Class.new(ThrottleGroupJob)
          child.undefine_batch_throttle(:throttle_running_workers_exceeded?)

          refute child.batch_throttle?(:throttle_running_workers_exceeded?)
          assert ThrottleGroupJob.batch_throttle?(:throttle_running_workers_exceeded?)
        end
      end

      describe ".define_batch_throttle" do
        it "does not add the throttle to the parent class" do
          child = Class.new(ThrottleGroupJob)
          child.define_batch_throttle(:child_throttle_exceeded?)

          assert child.batch_throttle?(:child_throttle_exceeded?)
          refute ThrottleGroupJob.batch_throttle?(:child_throttle_exceeded?)
        end
      end

      describe "#throttle_running_workers_exceeded?" do
        it "does not exceed throttle when no other slices are running" do
          slice = job.input.first

          refute job.send(:throttle_running_workers_exceeded?, slice)
        end

        it "exceeds throttle when other slices are running" do
          job.input.first.start!
          slice = job.input.last

          assert job.send(:throttle_running_workers_exceeded?, slice)
        end

        it "does not exceed throttle when other slices are failed" do
          job.input.first.fail!
          slice = job.input.last

          refute job.send(:throttle_running_workers_exceeded?, slice)
        end
      end

      describe "#throttle_running_jobs_exceeded?" do
        it "does not exceed throttle when no jobs are running" do
          job = ThrottleJob.create!

          refute job.send(:throttle_running_jobs_exceeded?)
        end

        it "does not exceed throttle when no other jobs are running" do
          job = ThrottleJob.new
          job.start!

          refute job.send(:throttle_running_jobs_exceeded?)
        end

        it "exceeds throttle when other jobs are running with same priority" do
          job1 = ThrottleJob.new
          job1.start!
          job = ThrottleJob.create!

          assert job.send(:throttle_running_jobs_exceeded?)
        end

        it "exceeds throttle when other group jobs are running with same priority" do
          job1 = ThrottleGroupJob.new
          job1.start!
          job = ThrottleGroupOtherJob.create!

          assert job.send(:throttle_running_jobs_exceeded?)
        end

        it "exceeds throttle when job has a lower priority" do
          job1 = ThrottleJob.new
          job1.start!
          job = ThrottleJob.create!(priority: 51)

          assert job.send(:throttle_running_jobs_exceeded?)
        end

        it "does not exceed throttle when job has a higher priority" do
          job1 = ThrottleJob.new
          job1.start!
          job = ThrottleJob.create!(priority: 49)

          refute job.send(:throttle_running_jobs_exceeded?)
        end

        it "does not exceed throttle when job has a higher priority and no worker throttle" do
          job1 = ThrottleJob.new
          job1.start!
          job = ThrottleJob.create!(priority: 49, throttle_running_workers: 0)

          assert job.send(:throttle_running_jobs_exceeded?)
        end

        it "does not exceed throttle when other slices are failed" do
          job1 = ThrottleJob.new
          job1.start
          job1.fail!
          job = ThrottleJob.create!

          refute job.send(:throttle_running_jobs_exceeded?)
        end

        it "does not exceed throttle when other slices are paused" do
          ThrottleJob.create!(state: :paused)
          job = ThrottleJob.create!

          refute job.send(:throttle_running_jobs_exceeded?)
        end
      end

      describe "#rocket_job_work" do
        before do
          job.start!
        end

        it "process all slices when all are queued" do
          refute job.rocket_job_work(worker, true)
          assert_predicate job, :completed?, -> { job.ai }
        end

        it "return true when other slices are running" do
          job.input.first.start!

          assert job.rocket_job_work(worker, true)
          assert_predicate job, :running?
          assert_equal 2, job.input.count
        end

        it "process non failed slices" do
          job.input.first.fail!

          refute job.rocket_job_work(worker, true)
          assert_predicate job, :failed?
          assert_equal 1, job.input.count
        end

        it "update filter when other slices are running" do
          job.input.first.start!

          assert job.rocket_job_work(worker, true)
          assert_predicate job, :running?
          assert_equal 2, job.input.count
          either_filter = [{:id.nin => [job.id]}, {:_type.nin => [job.class.name]}]

          assert_includes(either_filter, worker.current_filter, -> { ThrottleJob.all.to_a.ai })
        end

        it "returns slice when other slices are running for later processing" do
          job.input.first.start!

          assert job.rocket_job_work(worker, true)
          assert_predicate job, :running?
          assert_equal 1, job.input.running.count
          assert_equal 1, job.input.queued.count

          job.input.first.destroy

          assert_equal 1, job.input.count
          assert_equal 1, job.input.queued.count
          refute job.rocket_job_work(worker, true)
          assert_equal 0, job.input.count, -> { job.input.first.attributes.ai }
          assert_predicate job, :completed?, -> { job.ai }
        end
      end

      describe "#rocket_job_work with a batch throttle whose filter is nil or false" do
        [false, true].each do |false_filter|
          it "processes every slice, as though the throttle was not exceeded, when the filter is #{false_filter ? 'false' : 'nil'}" do
            nil_filter_job = NilFilterThrottleJob.new(false_filter: false_filter)
            nil_filter_job.upload do |stream|
              stream << "first"
              stream << "second"
            end
            nil_filter_job.throttled_by = "Throttled earlier"
            nil_filter_job.start!

            refute nil_filter_job.rocket_job_work(worker, true)
            assert_predicate nil_filter_job, :completed?, -> { nil_filter_job.ai }
            assert_equal %w[first second], nil_filter_job.output.flat_map(&:to_a)
            assert_empty worker.current_filter
            assert_nil nil_filter_job.reload.throttled_by, "Clears the reason, as when no throttle was exceeded"
          end
        end
      end

      describe "#rocket_job_work with a batch throttle that raises" do
        ["filter", "description", "save of the description"].each do |part|
          it "fails the slice that its worker still holds once the #{part} of the throttle raises" do
            raising_job = RaisingThrottleJob.new(raise_in: part)
            raising_job.upload { |stream| stream << "first" }
            raising_job.start!

            refute raising_job.rocket_job_work(worker, false), "Looks for other work at once"
            assert_nil raising_job.claimed_by_other, "No other worker can claim the slice while its throttle runs"

            slice = raising_job.input.first

            assert_predicate slice, :failed?
            assert_nil slice.worker_name
            assert_equal worker.name, slice.exception.worker_name
            assert_equal "The #{part} of the throttle failed", slice.exception.message
            assert_predicate raising_job, :failed?, "Fails, as it does once only failed slices are left"
          end
        end
      end
    end
  end
end

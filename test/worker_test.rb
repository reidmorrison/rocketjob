require_relative "test_helper"

class WorkerTest < Minitest::Test
  class SimpleJob < RocketJob::Job
    def perform
      # Do something here
    end
  end

  class ThrottledJob < RocketJob::Job
    self.throttle_running_jobs = 1

    def perform
      # Do something here
    end
  end

  # Its throttle is always exceeded, and its filter is nil, or false once `false_filter` is set, so that it throttles
  # nothing.
  class NilFilterThrottledJob < RocketJob::Job
    field :false_filter, type: Mongoid::Boolean, default: false

    define_throttle :always_exceeded?, filter: :no_filter

    def perform
      # Do something here
    end

    private

    def always_exceeded?
      true
    end

    def no_filter
      false_filter ? false : nil
    end
  end

  class BatchThrottleJob < RocketJob::Job
    include RocketJob::Batch

    # Only allow one to be processed at a time
    self.throttle_running_jobs    = 1
    self.throttle_running_workers = 1

    input_category slice_size: 1

    def perform(record)
      record
    end
  end

  class BeforeStartExceptionJob < RocketJob::Job
    before_start :throw_exception

    def perform
    end

    def throw_exception
      raise(ArgumentError, "Oh No")
    end
  end

  class AfterStartExceptionJob < RocketJob::Job
    after_start :throw_exception

    def perform
    end

    def throw_exception
      raise(ArgumentError, "Oh No")
    end
  end

  class BeforePerformExceptionJob < RocketJob::Job
    before_perform :throw_exception

    def perform
    end

    def throw_exception
      raise(ArgumentError, "Oh No")
    end
  end

  class SimpleBatchJob < RocketJob::Job
    include RocketJob::Batch

    self.destroy_on_complete = false

    input_category slice_size: 10
    output_category

    def perform(record)
      record
    end
  end

  # Worker that shuts down after a single poll so that #run can be exercised
  # without looping forever.
  class OneShotWorker < RocketJob::Worker
    def initialize(**args)
      super
      @poll_count = 0
    end

    def shutdown?
      @poll_count.positive?
    end

    def wait_for_shutdown?(_timeout = nil)
      @poll_count += 1
      false
    end
  end

  # Worker that records the sleep interval requested on each poll and shuts down
  # after a fixed number of polls so that #run can be exercised without looping
  # forever.
  class RecordingWorker < RocketJob::Worker
    attr_reader :sleep_seconds

    def initialize(max_polls: 1, **args)
      super(**args)
      @max_polls     = max_polls
      @poll_count    = 0
      @sleep_seconds = []
    end

    def shutdown?
      @poll_count >= @max_polls
    end

    def wait_for_shutdown?(timeout = nil)
      @sleep_seconds << timeout
      @poll_count += 1
      false
    end
  end

  describe RocketJob::Worker do
    let(:job) { SimpleJob.new }
    let(:throttled_job) { ThrottledJob.new }
    let(:batch_throttled_job) do
      job = BatchThrottleJob.new
      job.upload do |stream|
        stream << "first"
        stream << "second"
        stream << "third"
        stream << "fourth"
      end
      job.save!

      assert_equal 4, job.input.queued.count
      job
    end
    let(:processing_throttled_batch_job) do
      batch_throttled_job.start
      batch_throttled_job.sub_state = :processing
      batch_throttled_job.save!
      batch_throttled_job
    end
    let(:batch_job) { SimpleBatchJob.new }
    let(:worker) { RocketJob::Worker.new }
    # The id of a queued job of a class that this process does not have, such as one that a release removed.
    let(:removed_job) do
      RocketJob::Job.collection.insert_one(
        "_type"      => "WorkerTest::RemovedJob",
        "state"      => "queued",
        "priority"   => 50,
        "created_at" => Time.now
      ).inserted_id
    end

    before do
      RocketJob::Job.destroy_all
    end

    after do
      # destroy_all cannot load a job of a class that this process does not have, see removed_job.
      RocketJob::Job.collection.delete_many(_type: "WorkerTest::RemovedJob")
      RocketJob::Job.destroy_all
    end

    describe ".worker_name" do
      it "names a worker by its server and id" do
        assert_equal "host:1234:3", RocketJob::Worker.worker_name("host:1234", 3)
      end
    end

    describe ".on_server?" do
      it "matches a worker on the server" do
        assert RocketJob::Worker.on_server?("host:12:3", "host:12")
      end

      it "matches the name of the server itself" do
        assert RocketJob::Worker.on_server?("inline", "inline")
      end

      it "does not match a worker on a server whose name starts with the same characters" do
        refute RocketJob::Worker.on_server?("host:123:3", "host:12")
      end

      it "does not match a worker on a server whose name starts with the server's name and a colon" do
        refute RocketJob::Worker.on_server?("host:2:1", "host")
        assert RocketJob::Worker.on_server?("host:1", "host")
      end

      it "does not match without a worker name or a server name" do
        refute RocketJob::Worker.on_server?(nil, "host:12")
        refute RocketJob::Worker.on_server?("host:12:3", nil)
        refute RocketJob::Worker.on_server?("", "")
      end
    end

    describe ".on_server_pattern" do
      it "matches the worker names that .on_server? accepts" do
        pattern = RocketJob::Worker.on_server_pattern("host:12")

        assert_match pattern, "host:12:3"
        assert_match pattern, "host:12"
        refute_match pattern, "host:123:3"
        refute_match pattern, "other:host:12:3"
        refute_match pattern, "host:12:3:4"
      end

      it "matches the characters of the server name literally" do
        refute_match RocketJob::Worker.on_server_pattern("a.b:12"), "axb:12:3"
      end
    end

    describe ".server_name_of" do
      it "returns the server name without the worker id" do
        assert_equal "host:1234", RocketJob::Worker.server_name_of("host:1234:3")
      end

      it "returns a server name without a colon" do
        assert_equal "worker1", RocketJob::Worker.server_name_of("worker1:3")
      end

      it "returns a name without a worker id" do
        assert_equal "inline", RocketJob::Worker.server_name_of("inline")
      end
    end

    describe "inline worker defaults" do
      it "exposes the supplied id and server name" do
        w = RocketJob::Worker.new(id: 5, server_name: "server:1")

        assert_equal 5, w.id
        assert_equal "server:1", w.server_name
        assert_equal "server:1:5", w.name
      end

      it "behaves as a single always-alive worker" do
        assert_predicate worker, :alive?
        assert worker.join
        assert worker.kill
        assert worker.shutdown!
        refute_predicate worker, :shutdown?
        refute_predicate worker, :wait_for_shutdown?
        assert_kind_of Array, worker.backtrace
      end
    end

    describe "#run" do
      it "processes an available job and then stops" do
        SimpleJob.create!
        OneShotWorker.new.run
        # SimpleJob destroys itself on completion.
        assert_equal 0, SimpleJob.count
      end

      it "stops cleanly when there is no work" do
        # Should complete without raising even though no jobs are queued.
        OneShotWorker.new.run

        assert_equal 0, SimpleJob.count
      end

      it "polls again immediately after completing a regular job" do
        # Regression: a completed simple job must not force a full max_poll_seconds
        # wait before the next poll, otherwise a full queue drains one job per
        # poll interval instead of as fast as possible.
        SimpleJob.create!

        worker = RecordingWorker.new
        worker.run

        assert_equal [0], worker.sleep_seconds
      end

      it "waits the full poll interval when no work is available" do
        worker = RecordingWorker.new
        worker.run

        assert_equal [RocketJob::Config.max_poll_seconds], worker.sleep_seconds
      end

      it "processes the other jobs when this process cannot load the class of a job before them" do
        removed_job
        SimpleJob.create!
        OneShotWorker.new.run

        assert_equal 0, SimpleJob.count
        assert_predicate RocketJob::Job.collection.find(_id: removed_job, state: "queued"), :any?
      end

      describe "with a reloader" do
        # Records each pass that it runs, and whether one is running, as `Rails.application.reloader.wrap` runs it.
        let(:reloader) do
          Class.new do
            attr_reader :passes

            def initialize
              @passes = 0
            end

            def wrap
              @passes += 1
              @running = true
              yield
            ensure
              @running = false
            end

            def running?
              @running
            end
          end.new
        end

        let(:worker_class) do
          Class.new(RecordingWorker) do
            attr_reader :waited_in_reloader

            def wait_for_shutdown?(timeout = nil)
              (@waited_in_reloader ||= []) << RocketJob::Worker.reloader.running?
              super
            end
          end
        end

        before do
          RocketJob::Worker.reloader = reloader
        end

        after do
          RocketJob::Worker.reloader = nil
        end

        it "runs each pass in the reloader, and waits outside of it" do
          SimpleJob.create!
          wrapper               = reloader
          performed_in_reloader = nil
          worker                = worker_class.new(max_polls: 2)
          SimpleJob.stub_any_instance(:perform, -> { performed_in_reloader = wrapper.running? }) do
            worker.run
          end

          assert performed_in_reloader
          assert_equal 2, reloader.passes
          assert_equal [false, false], worker.waited_in_reloader
          assert_equal [0, RocketJob::Config.max_poll_seconds], worker.sleep_seconds
        end
      end
    end

    describe "#random_wait_interval" do
      it "returns random value between 0 and max_poll_seconds" do
        intervals = RocketJob::Config.stub(:max_poll_seconds, 0.5) do
          Array.new(100) { worker.random_wait_interval }
        end

        intervals.each do |seconds|
          assert_kind_of Float, seconds
          assert_operator seconds, :>=, 0, seconds
          assert_operator seconds, :<, 0.5, seconds
        end
        # Fractions of a second, rather than whole seconds, which for a poll interval below a second are always 0.
        assert_operator intervals.uniq.size, :>, 1, intervals
      end
    end

    describe "#add_to_current_filter" do
      it "creates new filter" do
        assert_equal({}, worker.current_filter)
        worker.add_to_current_filter(:id.nin => ["1234"])

        assert_equal({:id.nin => ["1234"]}, worker.current_filter)
      end

      it "adds to an existing filter" do
        assert_equal({}, worker.current_filter)
        worker.add_to_current_filter(:id.nin => ["1234"])
        worker.add_to_current_filter(_type: /MyJob/)

        assert_equal({:id.nin => ["1234"], _type: /MyJob/}, worker.current_filter)
      end

      it "adds to an existing filter key" do
        assert_equal({}, worker.current_filter)
        worker.add_to_current_filter(:id.nin => ["1234"])
        worker.add_to_current_filter(:id.nin => ["5678"])

        assert_equal({:id.nin => %w[1234 5678]}, worker.current_filter)
      end

      it "overrides existing key when not an array" do
        assert_equal({}, worker.current_filter)
        worker.add_to_current_filter(id: "1234")
        worker.add_to_current_filter(id: "5678")

        assert_equal({id: "5678"}, worker.current_filter)
      end
    end

    describe "#find_and_assign_job" do
      it "returns nil if no jobs available" do
        assert_nil worker.find_and_assign_job
      end

      it "returns the first job" do
        job.save!

        assert found_job = worker.find_and_assign_job, "Failed to find job"
        assert_equal job.id, found_job.id
      end

      it "assigns worker name and updates state to running" do
        job.save!

        assert found_job = worker.find_and_assign_job, "Failed to find job"
        found_job.reload

        assert_equal worker.name, found_job.worker_name
        assert_predicate found_job, :running?
      end

      it "ignores future dated jobs" do
        job.run_at = Time.now + 1.hour
        job.save!

        assert_nil worker.find_and_assign_job
      end

      it "Process future dated jobs when time is now" do
        job.run_at = Time.now
        job.save!

        assert found_job = worker.find_and_assign_job, "Failed to find job"
        assert_equal job.id, found_job.id
      end

      it "Process future dated jobs when time is in the past" do
        job.run_at = Time.now - 1.hour
        job.save!

        assert found_job = worker.find_and_assign_job, "Failed to find job"
        assert_equal job.id, found_job.id
      end

      it "fetches processing batch jobs" do
        batch_job.start!

        assert_equal :before, batch_job.sub_state
        assert_nil worker.find_and_assign_job

        batch_job.sub_state = :processing
        batch_job.save!

        assert found_job = worker.find_and_assign_job, "Failed to find job"
        assert_equal batch_job.id, found_job.id

        batch_job.sub_state = :after
        batch_job.save!

        assert_nil worker.find_and_assign_job
      end

      it "joins a running batch job without writing to the job document" do
        # Concurrency for a batch job is coordinated per-slice, so joining a
        # running batch job must be read-only. Writing worker_name/state on every
        # poll turns the job document into a write-contention hotspot at scale.
        batch_job.start!
        batch_job.sub_state = :processing
        batch_job.save!
        batch_job.set(worker_name: nil)

        assert found_job = worker.find_and_assign_job, "Failed to find running batch job"
        assert_equal batch_job.id, found_job.id

        batch_job.reload

        assert_nil batch_job.worker_name, "Joining a running batch job must not stamp worker_name"
      end

      it "excludes filtered jobs" do
        job.save!
        worker.add_to_current_filter(:id.nin => [job.id])

        assert_nil worker.find_and_assign_job
      end

      it "sorts based on priority" do
        batch_job.priority = 50
        batch_job.save!
        job.priority = 30
        job.save!

        assert found_job = worker.find_and_assign_job, "Failed to find job"
        assert_equal job.id, found_job.id

        job.priority = 90
        job.save!

        assert found_job = worker.find_and_assign_job, "Failed to find job"
        assert_equal batch_job.id, found_job.id
      end

      it "excludes running regular jobs" do
        job.start!

        assert_nil worker.find_and_assign_job
      end

      describe "with a queued job whose class this process cannot load" do
        include SemanticLogger::Test::Minitest

        it "skips the jobs of its class, and returns the next job" do
          removed_job
          job.save!

          assert found_job = worker.find_and_assign_job, "Failed to find job"
          assert_equal job.id, found_job.id
          assert_equal({:_type.nin => ["WorkerTest::RemovedJob"]}, worker.current_filter)
          assert_predicate RocketJob::Job.collection.find(_id: removed_job, state: "queued"), :any?
        end

        it "logs its class and its id, once for each class" do
          removed_job
          found  = []
          events = semantic_logger_events(silence: :error) do
            found << worker.find_and_assign_job
            # As when the filter of the worker is reset, see #reset_filter_if_expired.
            worker.current_filter = {}
            found << worker.find_and_assign_job
          end
          errors = events.select { |event| event.level == :error }

          assert_equal [nil, nil], found
          assert_equal 1, errors.size
          assert_includes errors.first.message, "WorkerTest::RemovedJob"
          assert_includes errors.first.message, removed_job.to_s
        end
      end
    end

    describe "#next_available_job" do
      it "returns nil when no jobs available" do
        assert_nil worker.next_available_job
      end

      it "returns a queued job" do
        job.save!

        assert (found_job = worker.next_available_job), -> { SimpleJob.all.to_a.ai }
        assert_equal job.id, found_job.id
      end

      it "returns a running batch job" do
        batch_job.start
        batch_job.sub_state = :processing
        batch_job.save!

        assert found_job = worker.next_available_job
        assert_equal batch_job.id, found_job.id
      end

      it "destroys expired jobs" do
        job.expires_at = 1.day.ago
        job.save!

        assert_nil worker.next_available_job
        assert_nil RocketJob::Job.where(id: job.id).first
      end

      it "returns a running batch job after it expired, rather than destroying it" do
        batch_job.expires_at = 1.day.ago
        batch_job.start
        batch_job.sub_state = :processing
        batch_job.save!

        assert found_job = worker.next_available_job
        assert_equal batch_job.id, found_job.id
        assert_predicate RocketJob::Job.where(id: batch_job.id), :exists?, "Must not destroy a job that started"
      end

      it "returns the first non-expired job" do
        job.expires_at = 1.day.ago
        job.save!

        batch_job.start
        batch_job.sub_state = :processing
        batch_job.save!

        assert found_job = worker.next_available_job
        assert_equal batch_job.id, found_job.id
      end

      it "handles exceptions when a job starts" do
        job = BeforeStartExceptionJob.create!

        assert_nil worker.next_available_job
        assert_predicate job.reload, :failed?
      end

      it "handles exceptions when a job starts" do
        job = AfterStartExceptionJob.create!

        assert_nil worker.next_available_job
        assert_predicate job.reload, :failed?
      end

      describe "throttles" do
        it "defines the throttles" do
          assert_equal 1, ThrottledJob.rocket_job_throttles.throttles.count, -> { ThrottledJob.rocket_job_throttles.throttles.ai }
        end

        it "honors regular job throttles" do
          throttled_job.start!
          job = ThrottledJob.create!

          assert_equal 2, ThrottledJob.count
          assert_equal 1, ThrottledJob.running.count
          assert_equal 1, ThrottledJob.queued.count
          assert_equal job.id, ThrottledJob.queued.first&.id
          assert_equal throttled_job.id, ThrottledJob.running.first&.id

          assert_nil worker.next_available_job, -> { ThrottledJob.all.to_a.ai }
        end

        it "return the job when others are queued, paused, failed, or complete" do
          RocketJob::Job.destroy_all
          job = ThrottledJob.create!
          ThrottledJob.create!(state: :failed)
          ThrottledJob.create!(state: :complete)
          ThrottledJob.create!(state: :paused)

          assert found_job = worker.next_available_job, -> { ThrottledJob.all.to_a.ai }
          assert_equal job.id, found_job.id
        end

        it "return nil when other jobs are running" do
          job1 = ThrottledJob.create!
          job  = ThrottledJob.new
          job.start!

          assert_equal 1, ThrottledJob.rocket_job_throttles.throttles.count, -> { ThrottledJob.rocket_job_throttles.throttles.ai }
          assert_equal 2, ThrottledJob.count
          assert_equal 1, ThrottledJob.running.count
          assert_equal 1, ThrottledJob.queued.count
          assert_equal job.id, ThrottledJob.running.first&.id
          assert_equal job1.id, ThrottledJob.queued.first&.id

          assert_nil worker.next_available_job, -> { (ThrottledJob.all.to_a + ThrottledJob.rocket_job_throttles.throttles).ai }
        end

        it "add job to filter when other jobs are running" do
          job1 = ThrottledJob.create!
          job  = ThrottledJob.new
          job.start!

          assert_equal 1, ThrottledJob.rocket_job_throttles.throttles.count, -> { ThrottledJob.rocket_job_throttles.throttles.ai }
          assert_equal 2, ThrottledJob.count
          assert_equal 1, ThrottledJob.running.count
          assert_equal 1, ThrottledJob.queued.count
          assert_equal job.id, ThrottledJob.running.first&.id
          assert_equal job1.id, ThrottledJob.queued.first&.id

          assert_nil worker.next_available_job, -> { ThrottledJob.all.to_a.ai }
          assert_equal({:_type.nin => [ThrottledJob.name]}, worker.current_filter)
        end

        [false, true].each do |false_filter|
          it "starts a job whose exceeded throttle returns a #{false_filter ? 'false' : 'nil'} filter, as though the throttle was not exceeded" do
            job = NilFilterThrottledJob.create!(false_filter: false_filter)

            assert found_job = worker.next_available_job, -> { NilFilterThrottledJob.all.to_a.ai }
            assert_equal job.id, found_job.id
            assert_predicate found_job, :running?
            assert_predicate job.reload, :running?
            assert_nil job.throttled_by
            assert_empty worker.current_filter
          end
        end

        it "records the throttle reason on the requeued job" do
          job1 = ThrottledJob.create!
          ThrottledJob.new.start!

          assert_nil worker.next_available_job, -> { ThrottledJob.all.to_a.ai }

          job1.reload

          assert_predicate job1, :queued?
          assert_equal "Throttled: maximum of 1 running jobs reached", job1.throttled_by
          assert job1.throttled_at, "throttled_at should be set"
        end

        it "clears a stale throttle reason when the job is later claimed" do
          job.throttled_by = "Throttled: maximum of 1 running jobs reached"
          job.throttled_at = Time.now
          job.save!

          assert found_job = worker.find_and_assign_job, "Failed to find job"
          assert_equal job.id, found_job.id

          found_job.reload

          assert_predicate found_job, :running?
          assert_nil found_job.throttled_by
          assert_nil found_job.throttled_at
        end

        it "allows a higher priority Batch queued job to replace a running one with a lower priority" do
          running_job = BatchThrottleJob.create!

          assert found_job = worker.next_available_job, -> { BatchThrottleJob.all.to_a.ai }
          assert_equal running_job.id, found_job.id

          higher_priority_job = BatchThrottleJob.create!(priority: 10)

          assert found_job = worker.next_available_job, -> { BatchThrottleJob.all.to_a.ai }
          assert_equal higher_priority_job.id, found_job.id
        end
      end

      describe "batch throttles" do
        before do
          if BatchThrottleJob.rocket_job_batch_throttles.throttles.none?
            skip "Sometimes a thread startup concurrency issue with `class_attribute` causes it to ignore batch throttles"
          end
        end

        it "defines the throttles" do
          assert_equal 1, BatchThrottleJob.rocket_job_batch_throttles.throttles.count, -> { ThrottledJob.rocket_job_batch_throttles.throttles.ai }
        end

        it "does not throttle with no running slices" do
          processing_throttled_batch_job

          assert found_job = worker.next_available_job, -> { processing_throttled_batch_job.input.all.to_a.ai }
          assert_equal batch_throttled_job.id, found_job.id
        end

        it "throttles above one" do
          processing_throttled_batch_job.input.first.start!

          # Throttle exceeded?
          assert processing_throttled_batch_job.rocket_job_work(worker, true), -> { processing_throttled_batch_job.input.all.to_a.ai }
          assert_equal 4, processing_throttled_batch_job.input.count
          assert_predicate processing_throttled_batch_job, :running?, -> { processing_throttled_batch_job.input.all.to_a.ai }
        end

        it "throttles above the limit" do
          processing_throttled_batch_job.input.first.start!

          # Throttle exceeded?
          assert processing_throttled_batch_job.rocket_job_work(worker, true), -> { processing_throttled_batch_job.input.all.to_a.ai }
          assert_equal 4, processing_throttled_batch_job.input.count
          assert_predicate processing_throttled_batch_job, :running?, -> { processing_throttled_batch_job.input.all.to_a.ai }
        end

        it "add job to filter when batch throttle exceeded" do
          processing_throttled_batch_job.input.first.start!

          assert processing_throttled_batch_job.rocket_job_work(worker, true), -> { processing_throttled_batch_job.input.all.to_a.ai }

          assert_equal({:id.nin => [processing_throttled_batch_job.id]}, worker.current_filter)
        end

        it "records the throttle reason on the batch job document" do
          processing_throttled_batch_job.input.first.start!

          assert processing_throttled_batch_job.rocket_job_work(worker, true), -> { processing_throttled_batch_job.input.all.to_a.ai }

          processing_throttled_batch_job.reload

          assert_equal "Throttled: maximum of 1 running workers reached", processing_throttled_batch_job.throttled_by
          assert processing_throttled_batch_job.throttled_at, "throttled_at should be set"
        end
      end
    end

    describe "#reset_filter_if_expired" do
      it "does not reset when time has not passed" do
        worker.add_to_current_filter(:id.nin => ["1234"])
        worker.reset_filter_if_expired

        assert_equal({:id.nin => ["1234"]}, worker.current_filter)
      end

      it "resets filter when time has passed" do
        worker.add_to_current_filter(:id.nin => ["1234"])
        stub_time_now(1.hour.from_now) do
          worker.reset_filter_if_expired
        end

        assert_equal({}, worker.current_filter)
      end

      it "resets filter to default where filter" do
        RocketJob::Config.stub(:where_filter, {:id.nin => ["5678"]}) do
          worker.add_to_current_filter(:id.nin => ["1234"])
          stub_time_now(1.hour.from_now) do
            worker.reset_filter_if_expired
          end

          assert_equal({:id.nin => ["5678"]}, worker.current_filter)
        end
      end
    end
  end
end

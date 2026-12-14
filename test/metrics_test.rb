require_relative "test_helper"
require "rocket_job/supervisor"

class MetricsTest < Minitest::Test
  class ReportJob < RocketJob::Job
    self.destroy_on_complete = false

    field :fail_with, type: String

    def perform
      raise(ArgumentError, "Report store unavailable") if fail_with

      :done
    end
  end

  class RetryingJob < RocketJob::Job
    include RocketJob::Plugins::Retry

    self.retry_limit = 2

    def perform
      raise(ArgumentError, "Report store unavailable")
    end
  end

  class ImportJob < RocketJob::Job
    include RocketJob::Batch

    self.destroy_on_complete = false

    input_category slice_size: 2

    before_batch :prepare

    def perform(record)
      raise(ArgumentError, "Bad record") if record == "bad"

      record
    end

    private

    def prepare
    end
  end

  class OneWorkerJob < RocketJob::Job
    include RocketJob::Batch

    self.throttle_running_workers = 1

    input_category slice_size: 1

    def perform(record)
      record
    end
  end

  class OneAtATimeJob < RocketJob::Job
    self.throttle_running_jobs = 1

    def perform
    end
  end

  class RetryingImportJob < RocketJob::Job
    include RocketJob::Batch
    include RocketJob::Plugins::Retry

    self.retry_limit = 2

    before_batch :prepare

    def perform(record)
      record
    end

    private

    def prepare
      raise(ArgumentError, "Lookup table unavailable")
    end
  end

  class PausableJob < RocketJob::Job
    self.pausable = true

    def perform
    end
  end

  # Its first before_slice callback pauses the job.
  class PausedInSliceJob < RocketJob::Job
    include RocketJob::Batch

    self.destroy_on_complete = false

    input_category slice_size: 1

    field :paused_once, type: Mongoid::Boolean, default: false

    before_slice :pause_once

    def perform(record)
      record
    end

    private

    def pause_once
      return if paused_once

      self.paused_once = true
      pause!
    end
  end

  class WindowJob < RocketJob::Job
    include RocketJob::Plugins::ProcessingWindow

    def perform
    end
  end

  # A worker pool that answers what RocketJob::Metrics.observe_workers asks it.
  class CountingPool
    attr_reader :living_count, :busy_count

    def initialize(living_count, busy_count)
      @living_count = living_count
      @busy_count   = busy_count
    end
  end

  # Gauges whose reads return what the test supplies, see #supply: each read waits until the test supplies what it
  # returns, so that the test decides when it finishes.
  class SuppliedGauges < RocketJob::Metrics::Gauges
    SERIES = ["test.items", "{item}", {"test.name" => "a"}].freeze

    def initialize
      super
      @supplied = Thread::Queue.new
    end

    # Supplies the readings that the next read returns, or an exception that it raises.
    def supply(readings)
      @supplied << readings
    end

    private

    def read
      readings = @supplied.pop
      raise(readings) if readings.is_a?(Exception)

      readings
    end
  end

  # The names of the threads that read gauges.
  READING_THREADS = ["rocketjob job counts", "rocketjob slice counts", "rocketjob supplied gauges"].freeze

  describe RocketJob::Metrics do
    include SemanticLogger::Test::Minitest

    before do
      RocketJob::Job.destroy_all
    end

    after do
      finish_reads
      RocketJob::Job.destroy_all
    end

    # Returns [Array<Thread>] the threads alive that read gauges, or only those of the supplied name.
    def reading_threads(name = nil)
      Thread.list.select { |thread| name ? thread.name == name : READING_THREADS.include?(thread.name) }
    end

    # Waits for the reads of gauges under way to finish.
    def finish_reads
      reading_threads.each(&:join)
    end

    # Returns [Array<SemanticLogger::Test::MetricEvent>] what the gauges report at one collection of the metrics,
    # which starts their next read, without waiting for it.
    def collect(gauges)
      semantic_logger_metrics { RocketJob::Metrics.logger.observe_metrics { |metrics| gauges.report(metrics) } }
    end

    # Returns [Array<SemanticLogger::Test::MetricEvent>] what the observers of RocketJob::Metrics.observe_jobs report
    # at their second collection, once the reads that the first one started have finished.
    def collect_jobs
      semantic_logger_metrics do
        RocketJob::Metrics.observe_jobs

        assert_empty SemanticLogger::Logger.processor.read_observers, "Nothing is reported until the first reads finish"
        finish_reads
      end
    end

    describe ".declare_dimension_keys" do
      it "declares every dimension key safe from the sensitive keys" do
        RocketJob::Metrics.declare_dimension_keys

        assert_empty RocketJob::Metrics::DIMENSION_KEYS - SemanticLogger.safe_dimension_keys
      end
    end

    describe "simple jobs" do
      it "times the perform as messaging.process.duration through the RocketJob logger" do
        metrics = semantic_logger_metrics { ReportJob.new.perform_now }

        assert_metric(
          metrics,
          name:       "messaging.process.duration",
          kind:       :histogram,
          unit:       "s",
          value:      Float,
          scope:      "RocketJob",
          dimensions: {
            "messaging.system.name"    => "rocket_job",
            "messaging.operation.name" => "process",
            "rocket_job.job.class"     => ReportJob.name
          }
        )
      end

      it "adds the class of the exception that the perform raised as error.type" do
        job     = ReportJob.new(fail_with: "yes")
        metrics = semantic_logger_metrics do
          job.start
          job.rocket_job_work(RocketJob::Worker.new, false)
        end

        assert_metric(metrics, name: "messaging.process.duration", dimensions: ->(dimensions) { dimensions["error.type"] == "ArgumentError" })
        assert_predicate job, :failed?
      end

      it "no longer names a metric after the job class" do
        metrics = semantic_logger_metrics { ReportJob.new.perform_now }

        refute(metrics.any? { |metric| metric.name.include?("/") }, -> { metrics.map(&:name).inspect })
      end
    end

    describe "job lifecycle" do
      it "counts each job created" do
        metrics = semantic_logger_metrics { ReportJob.create! }

        assert_metric(
          metrics,
          name:       "messaging.client.sent.messages",
          kind:       :counter,
          value:      1,
          unit:       "{message}",
          dimensions: {
            "messaging.system.name"    => "rocket_job",
            "messaging.operation.name" => "create",
            "rocket_job.job.class"     => ReportJob.name
          }
        )
      end

      it "records how long a job ran once it completes" do
        metrics = semantic_logger_metrics { ReportJob.new.perform_now }

        assert_metric(
          metrics,
          name:       "rocket_job.job.duration",
          kind:       :histogram,
          unit:       "s",
          dimensions: {"messaging.system.name" => "rocket_job", "rocket_job.job.class" => ReportJob.name}
        )
      end

      it "records how long a job ran once it fails, with the class of its exception" do
        job     = ReportJob.create!(fail_with: "yes")
        metrics = semantic_logger_metrics do
          job.start!
          job.rocket_job_work(RocketJob::Worker.new, false)
        end

        assert_metric(metrics, name: "rocket_job.job.duration", dimensions: ->(dimensions) { dimensions["error.type"] == "ArgumentError" })
      end

      it "records the class of its exception on each failure, also of a job that the Retry plugin queues again" do
        job     = RetryingJob.create!
        metrics = semantic_logger_metrics do
          3.times do
            job.reload
            job.run_at = nil
            job.start!
            job.rocket_job_work(RocketJob::Worker.new, false)
          end
        end

        assert_predicate job, :failed?
        error_types = metrics.select { |metric| metric.name == "rocket_job.job.duration" }.map { |metric| metric.dimensions["error.type"] }

        assert_equal %w[ArgumentError ArgumentError ArgumentError], error_types
      end

      it "records a job aborted once it started, as aborted" do
        job = ReportJob.create!
        job.start!
        metrics = semantic_logger_metrics { job.abort! }

        assert_metric(metrics, name: "rocket_job.job.duration", dimensions: ->(dimensions) { dimensions["error.type"] == "aborted" })
      end

      it "records nothing for a job aborted before it started" do
        job     = ReportJob.create!
        metrics = semantic_logger_metrics { job.abort! }

        refute(metrics.any? { |metric| metric.name == "rocket_job.job.duration" })
      end

      it "records the run of a job paused while it ran, once it is aborted" do
        job = PausableJob.create!
        job.start!
        job.pause!
        metrics = semantic_logger_metrics { job.abort! }

        assert_metric(metrics, name: "rocket_job.job.duration", dimensions: ->(dimensions) { dimensions["error.type"] == "aborted" })
      end

      it "records nothing for a job paused before it started, once it is aborted" do
        job = PausableJob.create!
        job.pause!
        metrics = semantic_logger_metrics { job.abort! }

        refute(metrics.any? { |metric| metric.name == "rocket_job.job.duration" })
      end

      it "records nothing for a job aborted while queued, after an event that it refused while it ran" do
        job = PausableJob.create!
        job.start!("host:1234:3")
        job.pause!
        assert_raises(AASM::InvalidTransition) { job.complete! }
        job.resume!
        job.worker_name = "host:1234:3"
        job.requeue!("host:1234")
        metrics = semantic_logger_metrics { job.abort! }

        refute(metrics.any? { |metric| metric.name == "rocket_job.job.duration" })
      end

      it "records a run once, when it fails, and not again when the failed job is aborted" do
        job     = ReportJob.create!(fail_with: "yes")
        metrics = semantic_logger_metrics do
          job.start!
          job.rocket_job_work(RocketJob::Worker.new, false)
          job.abort!
        end

        error_types = metrics.select { |metric| metric.name == "rocket_job.job.duration" }.map { |metric| metric.dimensions["error.type"] }

        assert_equal %w[ArgumentError], error_types
      end
    end

    describe "batch jobs" do
      let(:job) do
        job = ImportJob.new
        job.upload { |records| %w[a b c d e].each { |record| records << record } }
        job
      end

      it "times each slice, counts its records, and times the before_batch callbacks" do
        metrics = semantic_logger_metrics { job.perform_now }

        slices = metrics.select { |metric| metric.name == "rocket_job.slice.duration" }

        assert_equal 3, slices.size
        assert_metric(slices, name: "rocket_job.slice.duration", unit: "s", dimensions: {"messaging.system.name" => "rocket_job", "rocket_job.job.class" => ImportJob.name})

        records = metrics.select { |metric| metric.name == "rocket_job.slice.records" }

        assert_equal 5, records.sum(&:value)
        assert_metric(records, name: "rocket_job.slice.records", kind: :counter, unit: "{record}")

        assert_metric(
          metrics,
          name:       "rocket_job.batch.callback.duration",
          dimensions: {
            "messaging.system.name"          => "rocket_job",
            "rocket_job.job.class"           => ImportJob.name,
            "rocket_job.batch.callback.name" => "before_batch"
          }
        )
        refute(metrics.any? { |metric| metric.name == "messaging.process.duration" }, "A batch job is not one message")
      end

      it "records the run of a batch job whose before_batch failed, which the Retry plugin queues again" do
        job = RetryingImportJob.new
        job.upload { |records| records << "a" }
        metrics = semantic_logger_metrics do
          job.start
          job.rocket_job_work(RocketJob::Worker.new, false)
        end

        assert_predicate job, :queued?
        assert_metric(metrics, name: "rocket_job.job.duration", dimensions: ->(dimensions) { dimensions["error.type"] == "ArgumentError" })
      ensure
        job&.cleanup!
      end

      it "adds error.type to a slice that failed, and counts the records it processed before the failure" do
        job = ImportJob.new
        job.upload { |records| %w[a bad].each { |record| records << record } }
        metrics = semantic_logger_metrics do
          job.start
          job.rocket_job_work(RocketJob::Worker.new, false)
        end

        assert_metric(metrics, name: "rocket_job.slice.duration", dimensions: ->(dimensions) { dimensions["error.type"] == "ArgumentError" })
        assert_metric(metrics, name: "rocket_job.slice.records", value: 1)
        # The job fails once only failed slices are left, with the class name that its exception records.
        assert_metric(metrics, name: "rocket_job.job.duration", dimensions: ->(dimensions) { dimensions["error.type"] == "RocketJob::JobException" })
      ensure
        job&.cleanup!
      end

      it "records no slice that a before_slice callback gave back by pausing its job, until it is processed" do
        job = PausedInSliceJob.new
        job.upload { |records| %w[a b].each { |record| records << record } }
        job.start!
        metrics = semantic_logger_metrics { job.rocket_job_work(RocketJob::Worker.new, false) }

        assert_predicate job, :paused?
        refute(metrics.any? { |metric| metric.name.start_with?("rocket_job.slice.") }, -> { metrics.map(&:name).inspect })

        job.resume!
        metrics = semantic_logger_metrics { job.rocket_job_work(RocketJob::Worker.new, false) }

        assert_predicate job, :completed?
        assert_equal(2, metrics.count { |metric| metric.name == "rocket_job.slice.duration" })
      ensure
        job&.cleanup!
      end
    end

    describe "workers" do
      it "records how long a job waited for the worker that started it" do
        ReportJob.create!(created_at: Time.now - 30)
        worker  = RocketJob::Worker.new
        metrics = semantic_logger_metrics { assert worker.next_available_job }

        wait = assert_metric(
          metrics,
          name:       "rocket_job.queue.duration",
          dimensions: {"messaging.system.name" => "rocket_job", "rocket_job.job.class" => ReportJob.name}
        )
        assert_in_delta 30, wait.value, 2
      end

      it "records no wait for a job retried by hand, since when it became ready again is not kept" do
        job = ReportJob.create!(fail_with: "yes")
        job.start!
        job.rocket_job_work(RocketJob::Worker.new, false)
        job.retry!
        metrics = semantic_logger_metrics { job.start!("server:1") }

        refute(metrics.any? { |metric| metric.name == "rocket_job.queue.duration" })
      end

      it "records no wait for a job run with perform_now, which no worker started" do
        metrics = semantic_logger_metrics { ReportJob.new(created_at: Time.now - 30).perform_now }

        refute(metrics.any? { |metric| metric.name == "rocket_job.queue.duration" })
      end

      it "records no wait for a job that a plugin queues again as it starts, such as outside its processing window" do
        hour    = (Time.now.utc.hour + 12) % 24
        job     = WindowJob.create!(processing_schedule: "0 #{hour} * * * UTC", processing_duration: 1.hour)
        metrics = semantic_logger_metrics { job.start!("server:1") }

        assert_predicate job, :queued?
        refute(metrics.any? { |metric| metric.name == "rocket_job.queue.duration" })
      end

      it "counts each time that a throttle holds back a job" do
        OneAtATimeJob.create!(state: :running, started_at: Time.now)
        OneAtATimeJob.create!
        metrics = semantic_logger_metrics { assert_nil RocketJob::Worker.new.next_available_job }

        assert_metric(
          metrics,
          name:       "rocket_job.throttles",
          kind:       :counter,
          value:      1,
          dimensions: {
            "messaging.system.name"    => "rocket_job",
            "rocket_job.job.class"     => OneAtATimeJob.name,
            "rocket_job.throttle.name" => "throttle_running_jobs"
          }
        )
      end

      it "counts each time that a throttle holds back a slice of a batch job" do
        job = OneWorkerJob.new
        job.upload { |records| %w[a b].each { |record| records << record } }
        job.start!
        job.sub_state = :processing
        job.save!

        assert job.input.next_slice("other:1"), "Another worker processes the first slice"

        metrics = semantic_logger_metrics { assert job.rocket_job_work(RocketJob::Worker.new, false) }

        assert_metric(metrics, name: "rocket_job.throttles", value: 1,
                               dimensions: {"messaging.system.name"    => "rocket_job",
                                            "rocket_job.job.class"     => OneWorkerJob.name,
                                            "rocket_job.throttle.name" => "throttle_running_workers"})
      ensure
        job&.cleanup!
      end

      it "reports the busy and idle workers of a pool" do
        metrics = semantic_logger_metrics do
          RocketJob::Metrics.observe_workers(CountingPool.new(5, 2))
        end

        assert_metric(metrics, name: "rocket_job.worker.count", kind: :up_down_counter, value: 2, unit: "{worker}",
                               dimensions: {"messaging.system.name" => "rocket_job", "rocket_job.worker.state" => "busy"})
        assert_metric(metrics, name: "rocket_job.worker.count", kind: :up_down_counter, value: 3,
                               dimensions: {"messaging.system.name" => "rocket_job", "rocket_job.worker.state" => "idle"})
      end

      it "is busy only while it works on a job" do
        worker = RocketJob::Worker.new
        busy   = nil
        job    = ReportJob.new
        job.start
        job.stub(:rocket_job_work, ->(*) { busy = worker.busy? }) { worker.work_on(job) }

        assert busy
        refute_predicate worker, :busy?
      end
    end

    describe "the supervisor" do
      after do
        RocketJob::Config.report_job_counts = false
      end

      it "observes the workers, and the job counts only with report_job_counts" do
        supervisor = RocketJob::Supervisor.new(RocketJob::Server.new)
        observers  = supervisor.observe_metrics

        assert_equal 1, observers.size
        observers.each(&:remove)

        RocketJob::Config.report_job_counts = true
        observers = supervisor.observe_metrics

        assert_equal 3, observers.size
        observers.each(&:remove)
      end
    end

    describe "#rocket_job_ready_at" do
      it "is when the job was scheduled to run" do
        run_at = Time.now + 60

        assert_equal run_at, ReportJob.new(run_at: run_at).rocket_job_ready_at
      end

      it "is when the job was created, until it has started" do
        job = ReportJob.new

        assert_equal job.created_at, job.rocket_job_ready_at
        job.started_at = Time.now

        assert_nil job.rocket_job_ready_at
      end

      it "is when the job was created, for one scheduled to run before it was created" do
        job = ReportJob.new(run_at: Time.now - 3600)

        assert_equal job.created_at, job.rocket_job_ready_at
      end

      it "is when a job that started before was scheduled to run, only if after it last started" do
        job = ReportJob.new(started_at: Time.now - 60, run_at: Time.now - 120)

        assert_nil job.rocket_job_ready_at
        job.run_at = Time.now + 10

        assert_equal job.run_at, job.rocket_job_ready_at
      end
    end

    describe RocketJob::ThrottleDefinition do
      it "is named after its method, without a trailing _exceeded? or ?" do
        assert_equal "throttle_running_jobs", RocketJob::ThrottleDefinition.new(:throttle_running_jobs_exceeded?, :x).name
        assert_equal "dependent_jobs_running", RocketJob::ThrottleDefinition.new(:dependent_jobs_running?, :x).name
        assert_equal "Dependent jobs running", RocketJob::ThrottleDefinition.new(:dependent_jobs_running?, :x).extract_description(nil)
      end
    end

    describe RocketJob::Metrics::Gauges do
      let(:gauges) { SuppliedGauges.new }
      let(:log) { SemanticLogger::Test::CaptureLogEvents.new }
      let(:series) { SuppliedGauges::SERIES }

      before do
        gauges.logger = log
      end

      after do
        # A read that still waits for the test to supply its readings.
        reading_threads("rocketjob supplied gauges").each do |thread|
          thread.kill
          thread.join
        end
      end

      it "reads on a thread of its own, and reports the readings at the next collection" do
        assert_empty collect(gauges), "Nothing is reported until the first read finishes"
        assert_equal 1, reading_threads("rocketjob supplied gauges").size

        gauges.supply(series => 3)
        finish_reads

        assert_metric(collect(gauges), name: "test.items", kind: :gauge, value: 3, unit: "{item}", dimensions: {"test.name" => "a"})
      end

      it "reports the readings of each read once, and starts no other read while one is under way" do
        gauges.supply(series => 3)
        collect(gauges)
        finish_reads

        assert_metric(collect(gauges), name: "test.items", value: 3)
        assert_empty collect(gauges), "The read that the previous collection started is still under way"
        assert_equal 1, reading_threads("rocketjob supplied gauges").size
        warning = log.events.find { |event| event.level == :warn }

        assert_match(/still under way/, warning&.message)

        gauges.supply(series => 4)
        finish_reads

        assert_metric(collect(gauges), name: "test.items", value: 4)
        assert_empty collect(gauges), "The read that the previous collection started is still under way"
        assert_equal 1, log.events.count { |event| event.level == :warn }, "Only the first skipped read is logged"

        gauges.supply(series => 5)
        finish_reads
      end

      it "starts the next read once the last one kept its readings, though its thread has not ended yet" do
        ended = Thread::Queue.new
        # Keeps the reading thread alive once it has kept its readings, until the test lets it end.
        gauges.define_singleton_method(:refresh) do |**options|
          super(**options).tap { ended.pop if Thread.current.name == "rocketjob supplied gauges" }
        end
        gauges.supply(series => 3)
        collect(gauges)
        Thread.pass until gauges.instance_variable_get(:@readings)

        assert_metric(collect(gauges), name: "test.items", value: 3)
        assert_equal 2, reading_threads("rocketjob supplied gauges").size, "The next read started"
        assert_empty(log.events.select { |event| event.level == :warn })
      ensure
        2.times { ended << true }
        gauges.supply({})
      end

      it "does not end the read that a collection started when #refresh reads before it" do
        caller_thread = Thread.current
        go            = Thread::Queue.new
        # Holds the reading thread before it reads, so that #refresh reads first.
        gauges.define_singleton_method(:refresh) do |**options|
          go.pop unless Thread.current.equal?(caller_thread)
          super(**options)
        end
        collect(gauges)
        gauges.supply(series => 1)

        assert gauges.refresh
        assert_metric(collect(gauges), name: "test.items", value: 1)
        assert_equal 1, reading_threads("rocketjob supplied gauges").size, "No other read started"
        assert_match(/still under way/, log.events.find { |event| event.level == :warn }&.message)

        go << true
        gauges.supply(series => 2)
        finish_reads

        assert_metric(collect(gauges), name: "test.items", value: 2)
      ensure
        go << true
        gauges.supply({})
      end

      it "starts the next read once the last one ended without keeping its readings" do
        collect(gauges)
        reading_threads("rocketjob supplied gauges").each do |thread|
          thread.kill
          thread.join
        end

        assert_empty collect(gauges)
        assert_equal 1, reading_threads("rocketjob supplied gauges").size, "The next read started"
        assert_empty(log.events.select { |event| event.level == :warn })
      end

      it "logs a read that raises, reports nothing until a read succeeds, and then 0 once for a series it no longer has" do
        gauges.supply(series => 3)
        collect(gauges)
        finish_reads

        assert_metric(collect(gauges), name: "test.items", value: 3)

        gauges.supply(ArgumentError.new("Lost the connection to MongoDB"))
        finish_reads
        error = log.events.find { |event| event.level == :error }

        assert_instance_of ArgumentError, error&.exception
        assert_empty collect(gauges), "The counts of an earlier read are not reported"

        gauges.supply({})
        finish_reads

        assert_metric(collect(gauges), name: "test.items", value: 0, dimensions: {"test.name" => "a"})

        gauges.supply({})
        finish_reads

        assert_empty collect(gauges)
      end

      it "logs only the first of a run of reads that raise, until a read succeeds" do
        gauges.supply(ArgumentError.new("Lost the connection to MongoDB"))

        refute gauges.refresh
        gauges.supply(ArgumentError.new("Lost the connection to MongoDB"))

        refute gauges.refresh
        assert_equal 1, log.events.count { |event| event.level == :error }, "Only the first of a run of failures is logged"

        gauges.supply(series => 3)

        assert gauges.refresh
        gauges.supply(ArgumentError.new("Lost the connection to MongoDB again"))

        refute gauges.refresh
        assert_equal 2, log.events.count { |event| event.level == :error }, "Only the first of a run of failures is logged"
      end

      it "reads on the calling thread with #refresh" do
        gauges.supply(series => 5)

        assert gauges.refresh
        assert_metric(collect(gauges), name: "test.items", value: 5)
      end

      it "keeps no readings when #refresh raises, not even those of an earlier read that were not reported" do
        gauges.supply(series => 5)

        assert gauges.refresh
        gauges.supply(ArgumentError.new("Lost the connection to MongoDB"))

        refute gauges.refresh
        assert_empty collect(gauges)
        error = log.events.find { |event| event.level == :error }

        assert_equal "Failed to read the gauges: none are reported, and no further failure is logged, until a read succeeds",
                     error&.message
      end

      it "names its reading thread after its class" do
        finish = Thread::Queue.new
        [RocketJob::Metrics::JobCounts.new, RocketJob::Metrics::SliceCounts.new].each do |counts|
          # Holds the read, so that its thread is still alive when the names are read.
          counts.define_singleton_method(:read) do
            finish.pop
            {}
          end
          collect(counts)
        end

        assert_equal ["rocketjob job counts", "rocketjob slice counts"], reading_threads.map(&:name).sort
      ensure
        2.times { finish << true }
      end
    end

    describe RocketJob::Metrics::JobCounts do
      it "reports the jobs in each state, the queue latency, and the slices left" do
        ReportJob.create!(created_at: Time.now - 60)
        ReportJob.create!
        ReportJob.create!(run_at: Time.now + 3600)
        ReportJob.create!(state: :failed, started_at: Time.now, completed_at: Time.now)
        batch = ImportJob.new
        batch.upload { |records| %w[a b c].each { |record| records << record } }
        batch.start
        batch.sub_state = :processing
        batch.save!

        metrics = collect_jobs

        counts = metrics.select { |metric| metric.name == "rocket_job.job.count" }.
                 to_h { |metric| [[metric.dimensions["rocket_job.job.class"], metric.dimensions["rocket_job.job.state"]], metric.value] }

        assert_equal 2, counts[[ReportJob.name, "queued"]]
        assert_equal 1, counts[[ReportJob.name, "scheduled"]]
        assert_equal 1, counts[[ReportJob.name, "failed"]]
        assert_equal 1, counts[[ImportJob.name, "running"]]

        latency = assert_metric(metrics, name: "rocket_job.queue.latency", kind: :gauge, unit: "s",
                                         dimensions: {"messaging.system.name" => "rocket_job", "rocket_job.job.class" => ReportJob.name})
        assert_in_delta 60, latency.value, 2

        assert_metric(metrics, name: "rocket_job.slice.count", kind: :gauge, value: 2, unit: "{slice}",
                               dimensions: {"messaging.system.name" => "rocket_job", "rocket_job.job.class" => ImportJob.name,
                                            "rocket_job.slice.state" => "queued"})
      ensure
        batch&.cleanup!
      end

      it "reads when each queued job became ready to run as the job does, see #rocket_job_ready_at" do
        # Scheduled to run before it was created: ready once it was created.
        ReportJob.create!(created_at: Time.now - 60, run_at: Time.now - 3600)
        # Retried by hand, with the run_at of its first run: when it became ready again is not kept.
        ReportJob.create!(started_at: Time.now - 30, run_at: Time.now - 7200)

        job_counts = RocketJob::Metrics::JobCounts.new

        assert job_counts.refresh
        latency = assert_metric(collect(job_counts), name: "rocket_job.queue.latency")

        assert_in_delta 60, latency.value, 2
      end

      it "leaves out a running batch job whose class cannot be loaded, or is not a batch job here" do
        RocketJob::Job.collection.insert_one(_type: "GoneBatchJob", state: "running", sub_state: "processing")
        RocketJob::Job.collection.insert_one(_type: ReportJob.name, state: "running", sub_state: "processing")
        batch = ImportJob.new
        batch.upload { |records| %w[a b c].each { |record| records << record } }
        batch.start
        batch.sub_state = :processing
        batch.save!

        metrics = collect_jobs

        assert_metric(metrics, name: "rocket_job.job.count", value: 1,
                               dimensions: ->(dimensions) { dimensions["rocket_job.job.class"] == "GoneBatchJob" })
        assert_metric(metrics, name: "rocket_job.job.count", value: 1,
                               dimensions: ->(dimensions) { dimensions["rocket_job.job.class"] == ReportJob.name })
        slice_counts = metrics.select { |metric| metric.name == "rocket_job.slice.count" }

        assert_equal [ImportJob.name], slice_counts.map { |metric| metric.dimensions["rocket_job.job.class"] }.uniq
      ensure
        batch&.cleanup!
        RocketJob::Job.collection.delete_many(_type: "GoneBatchJob")
      end

      it "reports 0 once for the slices of a batch job that no longer has any left" do
        batch = ImportJob.new
        batch.upload { |records| %w[a b c].each { |record| records << record } }
        batch.start
        batch.sub_state = :processing
        batch.save!
        slice_counts = RocketJob::Metrics::SliceCounts.new

        assert slice_counts.refresh
        assert_metric(collect(slice_counts), name: "rocket_job.slice.count", value: 2)

        batch.input.drop

        # Waits for the read that the collection started, which may have read the slices before they were dropped.
        assert slice_counts.refresh
        assert_metric(collect(slice_counts), name: "rocket_job.slice.count", value: 0)
        assert slice_counts.refresh
        assert_empty collect(slice_counts)
      ensure
        batch&.cleanup!
      end

      it "reports 0 once for a series that no longer has any jobs" do
        job        = ReportJob.create!(state: :failed, started_at: Time.now, completed_at: Time.now)
        job_counts = RocketJob::Metrics::JobCounts.new

        assert job_counts.refresh
        assert_metric(collect(job_counts), name: "rocket_job.job.count", value: 1)

        job.destroy

        # Waits for the read that the collection started, which may have read the job before it was destroyed.
        assert job_counts.refresh
        assert_metric(collect(job_counts), name: "rocket_job.job.count", value: 0,
                                           dimensions: ->(dimensions) { dimensions["rocket_job.job.state"] == "failed" })
        assert job_counts.refresh
        assert_empty collect(job_counts)
      end
    end
  end
end

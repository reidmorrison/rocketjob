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

  describe RocketJob::Metrics do
    include SemanticLogger::Test::Minitest

    before do
      RocketJob::Job.destroy_all
    end

    after do
      RocketJob::Job.destroy_all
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

      it "adds error.type to a slice that failed, and counts none of its records" do
        job = ImportJob.new
        job.upload { |records| %w[a bad].each { |record| records << record } }
        metrics = semantic_logger_metrics do
          job.start
          job.rocket_job_work(RocketJob::Worker.new, false)
        end

        assert_metric(metrics, name: "rocket_job.slice.duration", dimensions: ->(dimensions) { dimensions["error.type"] == "ArgumentError" })
        refute(metrics.any? { |metric| metric.name == "rocket_job.slice.records" })
        # The job fails once only failed slices are left, with the class name that its exception records.
        assert_metric(metrics, name: "rocket_job.job.duration", dimensions: ->(dimensions) { dimensions["error.type"] == "RocketJob::JobException" })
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
    end

    describe "#ready_at" do
      it "is when the job was scheduled to run" do
        run_at = Time.now + 60

        assert_equal run_at, ReportJob.new(run_at: run_at).ready_at
      end

      it "is when the job was created, until it has started" do
        job = ReportJob.new

        assert_equal job.created_at, job.ready_at
        job.started_at = Time.now

        assert_nil job.ready_at
      end
    end

    describe RocketJob::ThrottleDefinition do
      it "is named after its method, without a trailing _exceeded? or ?" do
        assert_equal "throttle_running_jobs", RocketJob::ThrottleDefinition.new(:throttle_running_jobs_exceeded?, :x).name
        assert_equal "dependent_jobs_running", RocketJob::ThrottleDefinition.new(:dependent_jobs_running?, :x).name
        assert_equal "Dependent jobs running", RocketJob::ThrottleDefinition.new(:dependent_jobs_running?, :x).extract_description(nil)
      end
    end
  end
end

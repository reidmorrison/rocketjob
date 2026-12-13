require_relative "../test_helper"
require "active_job"
require "rocket_job/extensions/rocket_job_adapter"
require "open3"

module Extensions
  class RocketJobAdapterTest < Minitest::Test
    class AdapterTestJob < ActiveJob::Base
      self.queue_adapter = :rocket_job

      def perform(value)
        value
      end
    end

    class PriorityTestJob < AdapterTestJob
      queue_with_priority 20
    end

    class PlainJob < RocketJob::Job
      def perform
      end
    end

    describe ActiveJob::QueueAdapters::RocketJobAdapter do
      before do
        ActiveJob::Base.logger = ActiveSupport::TaggedLogging.new(::Logger.new(IO::NULL))
        RocketJob::Jobs::ActiveJob.delete_all
      end

      after do
        RocketJob::Jobs::ActiveJob.delete_all
      end

      it "is the adapter that Active Job creates for :rocket_job" do
        assert_kind_of ActiveJob::QueueAdapters::RocketJobAdapter, AdapterTestJob.queue_adapter
      end

      it "is loaded when Active Job loads after Rocket Job, as in a server" do
        # In a process of its own, since this one loaded Active Job and the adapter already. It sets the queue adapter
        # as Rails does: in a hook that it registers after it loads Active Job, which runs once `ActiveJob::Base` loads.
        script = <<~RUBY
          require "rocketjob"
          require "active_job"
          ActiveSupport.on_load(:active_job) { self.queue_adapter = :rocket_job }
          print ActiveJob::Base.queue_adapter.class.name
        RUBY
        output, errors, status = Open3.capture3(RbConfig.ruby, "-I", File.expand_path("../../lib", __dir__), "-e", script)

        assert_predicate status, :success?, errors
        assert_equal ActiveJob::QueueAdapters::RocketJobAdapter.name, output, errors
      end

      describe "#enqueue" do
        it "queues a Rocket Job for perform_later" do
          active_job = AdapterTestJob.perform_later("hello")
          job        = RocketJob::Jobs::ActiveJob.find(active_job.provider_job_id)

          assert_predicate job, :queued?
          assert_nil job.run_at
          assert_equal AdapterTestJob.name, job.active_job_class
          assert_equal active_job.job_id, job.active_job_id
          assert_equal "default", job.active_job_queue
          assert_equal AdapterTestJob.name, job.description
        end

        it "keeps the priority of the Active Job" do
          active_job = PriorityTestJob.perform_later("hello")

          assert_equal 20, RocketJob::Jobs::ActiveJob.find(active_job.provider_job_id).priority
        end

        it "performs the Active Job when the Rocket Job runs" do
          active_job = AdapterTestJob.perform_later("hello")
          job        = RocketJob::Jobs::ActiveJob.find(active_job.provider_job_id)

          assert_equal "hello", job.perform
        end

        it "tags the entries logged while it runs with the class and id of the Active Job, and its own id as provider_job_id" do
          active_job = AdapterTestJob.perform_later("hello")
          job        = RocketJob::Jobs::ActiveJob.find(active_job.provider_job_id)
          tags       = job.stub(:perform, -> { SemanticLogger.named_tags }) do
            job.perform_now
          end

          assert_equal({job_class: AdapterTestJob.name, job_id: active_job.job_id, provider_job_id: job.id.to_s}, tags)
        end
      end

      describe "metrics" do
        include SemanticLogger::Test::Minitest

        before do
          RocketJob::Job.delete_all
        end

        after do
          PlainJob.delete_all
        end

        it "names the class of the Active Job, rather than the class that runs every Active Job" do
          metrics = semantic_logger_metrics do
            active_job = AdapterTestJob.perform_later("hello")
            RocketJob::Jobs::ActiveJob.find(active_job.provider_job_id).perform_now
          end

          %w[messaging.client.sent.messages messaging.process.duration].each do |name|
            assert_metric(metrics, name: name, dimensions: ->(dimensions) { dimensions["rocket_job.job.class"] == AdapterTestJob.name })
          end
          refute(metrics.any? { |metric| metric.dimensions["rocket_job.job.class"] == RocketJob::Jobs::ActiveJob.name })
        end

        it "counts the jobs by the class of the Active Job, and the other jobs by their own class" do
          AdapterTestJob.perform_later("hello")
          PriorityTestJob.perform_later("hello")
          PriorityTestJob.perform_later("hello")
          PlainJob.create!
          # Saved without the class of its Active Job.
          RocketJob::Jobs::ActiveJob.create!

          counts = RocketJob::Job.state_counts.to_h { |row| [[row[:job_class], row[:state]], row[:count]] }

          assert_equal(
            {
              [AdapterTestJob.name, :queued]             => 1,
              [PriorityTestJob.name, :queued]            => 2,
              [PlainJob.name, :queued]                   => 1,
              [RocketJob::Jobs::ActiveJob.name, :queued] => 1
            },
            counts
          )
        end
      end

      describe "#enqueue_at" do
        it "schedules a Rocket Job for set(wait:)" do
          active_job = AdapterTestJob.set(wait: 5.minutes).perform_later("hello")
          job        = RocketJob::Jobs::ActiveJob.find(active_job.provider_job_id)

          assert_predicate job, :scheduled?
          assert_in_delta 5.minutes.from_now.to_f, job.run_at.to_f, 5
        end
      end

      describe ".enqueue" do
        it "queues a Rocket Job when called on the class" do
          job = ActiveJob::QueueAdapters::RocketJobAdapter.enqueue(AdapterTestJob.new("hello"))

          assert_predicate job, :persisted?
          assert_equal AdapterTestJob.name, job.active_job_class
        end
      end

      describe ".enqueue_after_transaction_commit?" do
        it "answers as an instance does, when Active Job asks the adapter" do
          adapter = ActiveJob::QueueAdapters::RocketJobAdapter
          unless adapter.method_defined?(:enqueue_after_transaction_commit?)
            skip "Active Job #{ActiveJob.version} does not ask the adapter"
          end

          assert_equal adapter.new.enqueue_after_transaction_commit?, adapter.enqueue_after_transaction_commit?
        end
      end
    end
  end
end

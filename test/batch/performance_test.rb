require_relative "../test_helper"

module Batch
  class PerformanceTest < Minitest::Test
    describe RocketJob::Batch::Performance do
      let(:performance) { RocketJob::Batch::Performance.new }

      before do
        RocketJob::Server.destroy_all
        RocketJob::Job.destroy_all
      end

      after do
        RocketJob::Server.destroy_all
        RocketJob::Job.destroy_all
      end

      # Builds a persisted server in the supplied state, whose heartbeat reports the supplied number of workers.
      def create_server(name:, state:, heartbeat_at: Time.now, workers: 2)
        server           = RocketJob::Server.new(name: name, state: state)
        server.heartbeat = RocketJob::Heartbeat.new(updated_at: heartbeat_at, workers: workers)
        server.save!
        server
      end

      describe "#run_test_case" do
        it "raises without a running server, rather than waiting for a job that no worker processes" do
          create_server(name: "paused:1", state: :paused)
          create_server(name: "stopping:1", state: :stopping)
          create_server(name: "zombie:1", state: :running, heartbeat_at: 5.minutes.ago)
          performance.define_singleton_method(:sleep) { |_seconds| raise(Minitest::Assertion, "Waited for the job") }

          error = nil

          capture_io { error = assert_raises(RuntimeError) { performance.run_test_case(10) } }

          assert_equal "Please start workers before starting the performance test", error.message
          assert_equal 0, RocketJob::Job.count
        end

        it "reports the running servers and their workers" do
          create_server(name: "running:1", state: :running, workers: 3)
          create_server(name: "paused:1", state: :paused)
          # Processes the job in place of the workers of the running server.
          performance.define_singleton_method(:sleep) { |_seconds| RocketJob::Jobs::PerformanceJob.last.perform_now }

          result = nil
          capture_io { result = performance.run_test_case(10) }

          assert_equal 10, result[:count]
          assert_equal 1, result[:servers]
          assert_equal 3, result[:workers]
        end
      end
    end
  end
end

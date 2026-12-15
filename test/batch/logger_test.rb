require_relative "../test_helper"

module Batch
  class LoggerTest < Minitest::Test
    class LoggerJob < RocketJob::Job
      include RocketJob::Batch

      def perform(record)
        logger.debug("DONE", value: 123, record: record)
      end
    end

    describe RocketJob::Batch::Logger do
      include SemanticLogger::Test::Minitest

      let :job do
        LoggerJob.new
      end

      before do
        LoggerJob.delete_all
      end

      after do
        SemanticLogger.flush
      end

      describe "#logger" do
        it "uses semantic logger" do
          assert_kind_of SemanticLogger::Logger, job.logger, job.logger.ai
          assert_equal job.class.name, job.logger.name, job.logger.ai
        end

        it "allows perform to log its own data" do
          job.upload do |stream|
            stream << "first"
          end
          events = semantic_logger_events { job.perform_now }

          assert_semantic_logger_event(
            events.find { |event| event.message == "DONE" },
            level:   :debug,
            name:    LoggerJob.name,
            payload: {value: 123, record: "first"}
          )
        end

        it "adds start logging" do
          job.upload do |stream|
            stream << "first"
            stream << "second"
          end
          info_called = false
          job.logger.stub(:info, ->(description, _payload) { info_called = true if description == "Start" }) do
            job.perform_now
          end

          assert info_called, "In Batch::Logger.rocket_job_batch_log_state_change logger.info('Start') not called"
        end

        it "adds completed logging" do
          job.upload do |stream|
            stream << "first"
            stream << "second"
          end
          measure_called = false
          # Yields, as measure_info does, so that the slice is processed.
          job.logger.stub(:measure_info, lambda { |description, *_args, &block|
            measure_called = true if description.include?("Completed slice")
            block.call
          }) do
            job.perform_now
          end

          assert measure_called, "In Batch::Logger.around_slice logger.measure_info('Completed slice') not called"
          assert_predicate job, :completed?
        end

        it "logs state transitions" do
          description = nil
          payload     = nil
          job.logger.stub(:info, ->(description_, payload_) { description = description_, payload = payload_ }) do
            job.start
          end

          assert_equal "Start", description.first
          assert_equal :start, payload[:event]
          assert_equal :queued, payload[:from]
          assert_equal :running, payload[:to]
        end
      end
    end
  end
end

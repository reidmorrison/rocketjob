require_relative "../test_helper"

module Plugins
  class ProcessingWindowTest < Minitest::Test
    class ProcessingWindowJob < RocketJob::Job
      include RocketJob::Plugins::ProcessingWindow

      def perform
        "DONE"
      end
    end

    describe RocketJob::Plugins::ProcessingWindow do
      before do
        # destroy_all could create new instances
        ProcessingWindowJob.delete_all

        assert_equal 0, ProcessingWindowJob.count
      end

      after do
        @job.destroy if @job && !@job.new_record?
        ProcessingWindowJob.delete_all
      end

      describe "#create!" do
        it "queues a new job" do
          @job = ProcessingWindowJob.create!(processing_schedule: "0 1 * * *", processing_duration: 1.hour)

          assert_predicate @job, :valid?
          refute_predicate @job, :new_record?
        end

        describe "timezones are supported" do
          it "handles UTC" do
            time = Time.parse("2015-12-09 17:50:05 UTC")
            stub_time_now(time) do
              @job = ProcessingWindowJob.create!(processing_schedule: "0 1 * * * UTC", processing_duration: 1.hour)
            end

            assert_predicate @job, :valid?
            refute_predicate @job, :new_record?
            assert_equal Time.parse("2015-12-10 01:00:00 UTC"), @job.run_at
          end

          it "handles Eastern" do
            time = Time.parse("2015-12-09 17:50:05 UTC")
            stub_time_now(time) do
              @job = ProcessingWindowJob.create!(processing_schedule: "0 1 * * * America/New_York", processing_duration: 1.hour)
            end

            assert_predicate @job, :valid?
            refute_predicate @job, :new_record?
            assert_equal Time.parse("2015-12-10 06:00:00 UTC"), @job.run_at
          end
        end

        it "runs a job created in the first second of its processing window now" do
          stub_time_now(Time.parse("2015-12-09 17:00:00.25 UTC")) do
            @job = ProcessingWindowJob.create!(processing_schedule: "0 17 * * * UTC", processing_duration: 1.hour)
          end

          assert_nil @job.run_at
        end

        describe "with a later run_at" do
          # Returns [ProcessingWindowJob] a job created at the supplied time, to run at the supplied run_at.
          def create_job(now, run_at)
            stub_time_now(Time.parse(now)) do
              ProcessingWindowJob.create!(
                processing_schedule: "0 17 * * * UTC",
                processing_duration: 1.hour,
                run_at:              Time.parse(run_at)
              )
            end
          end

          it "keeps it when it is inside a processing window" do
            @job = create_job("2015-12-09 16:50:05 UTC", "2015-12-11 17:30:00 UTC")

            assert_equal Time.parse("2015-12-11 17:30:00 UTC"), @job.run_at
          end

          it "runs the job at the start of the next window after it, when it is outside a window" do
            @job = create_job("2015-12-09 16:50:05 UTC", "2015-12-11 12:00:00 UTC")

            assert_equal Time.parse("2015-12-11 17:00:00 UTC"), @job.run_at
          end

          it "runs the job at the start of the next window after it, also while the window is open" do
            @job = create_job("2015-12-09 17:30:00 UTC", "2015-12-11 12:00:00 UTC")

            assert_equal Time.parse("2015-12-11 17:00:00 UTC"), @job.run_at
          end
        end
      end

      describe "#rocket_job_processing_window_active?" do
        it "returns true when in the processing window" do
          time   = Time.parse("2015-12-09 17:50:05 UTC")
          @job   = ProcessingWindowJob.new(processing_schedule: "0 17 * * * UTC", processing_duration: 1.hour)
          result = stub_time_now(time) do
            @job.rocket_job_processing_window_active?
          end

          assert result, @job.attributes.ai
        end

        it "returns false when not in the processing window" do
          time   = Time.parse("2015-12-09 16:50:05 UTC")
          @job   = ProcessingWindowJob.new(processing_schedule: "0 17 * * * UTC", processing_duration: 1.hour)
          result = stub_time_now(time) do
            @job.rocket_job_processing_window_active?
          end

          refute result, @job.attributes.ai
        end

        it "returns true in the first second of the processing window" do
          time   = Time.parse("2015-12-09 17:00:00.25 UTC")
          @job   = ProcessingWindowJob.new(processing_schedule: "0 17 * * * UTC", processing_duration: 1.hour)
          result = stub_time_now(time) do
            @job.rocket_job_processing_window_active?
          end

          assert result, @job.attributes.ai
        end

        it "returns false once the processing window has ended" do
          time   = Time.parse("2015-12-09 18:00:00 UTC")
          @job   = ProcessingWindowJob.new(processing_schedule: "0 17 * * * UTC", processing_duration: 1.hour)
          result = stub_time_now(time) do
            @job.rocket_job_processing_window_active?
          end

          refute result, @job.attributes.ai
        end
      end

      describe "#valid?" do
        it "fails on missing processing_schedule" do
          @job = ProcessingWindowJob.new

          refute_predicate @job, :valid?
          assert_equal "can't be blank", @job.errors.messages[:processing_schedule].first
          assert_equal "can't be blank", @job.errors.messages[:processing_duration].first
        end

        it "fails on bad cron schedule" do
          @job = ProcessingWindowJob.new(processing_schedule: "blah")

          refute_predicate @job, :valid?
          assert_equal "Invalid schedule: \"blah\"", @job.errors.messages[:processing_schedule].first
        end

        it "passes on valid cron schedule" do
          @job = ProcessingWindowJob.new(processing_schedule: "0 1 * * *", processing_duration: 1.hour)

          assert_predicate @job, :valid?
        end
      end

      describe "#retry!" do
        before do
          stub_time_now(Time.parse("2015-12-09 17:30:00 UTC")) do
            @job = ProcessingWindowJob.create!(processing_schedule: "0 17 * * * UTC", processing_duration: 1.hour)
            @job.start!("server:1")
            @job.fail!("server:1", "Oh No")
          end
        end

        it "runs a job retried after its window closed at the start of the next window" do
          stub_time_now(Time.parse("2015-12-09 18:30:00 UTC")) do
            @job.retry!
          end

          assert_equal Time.parse("2015-12-10 17:00:00 UTC"), @job.reload.run_at
        end

        it "keeps the later run_at of a retry, such as the delay of the Retry plugin, when it is inside a window" do
          stub_time_now(Time.parse("2015-12-09 18:30:00 UTC")) do
            @job.run_at = Time.parse("2015-12-12 17:15:00 UTC")
            @job.retry!
          end

          assert_equal Time.parse("2015-12-12 17:15:00 UTC"), @job.reload.run_at
        end
      end

      describe "#perform_now" do
        it "runs a job outside its processing window now, without saving it" do
          stub_time_now(Time.parse("2015-12-09 16:50:05 UTC")) do
            @job = ProcessingWindowJob.new(processing_schedule: "0 17 * * * UTC", processing_duration: 1.hour)

            assert_equal "DONE", @job.perform_now
          end

          assert_predicate @job, :completed?, @job.attributes.ai
          assert_predicate @job, :new_record?
          assert_equal 0, ProcessingWindowJob.count
        end
      end

      describe "re-queue" do
        it "schedules a job started after its processing window closed for the start of the next window" do
          stub_time_now(Time.parse("2015-12-09 17:30:00 UTC")) do
            @job = ProcessingWindowJob.create!(processing_schedule: "0 17 * * * UTC", processing_duration: 1.hour)
          end

          assert_nil @job.run_at

          stub_time_now(Time.parse("2015-12-09 18:10:00 UTC")) do
            @job.start!("server:1")
          end

          assert_predicate @job, :queued?, @job.attributes.ai
          assert_nil @job.worker_name
          assert_equal Time.parse("2015-12-10 17:00:00 UTC"), @job.run_at
          assert_equal Time.parse("2015-12-10 17:00:00 UTC"), @job.reload.run_at
        end

        it "keeps the later run_at of a job started before it, when it is inside a window" do
          stub_time_now(Time.parse("2015-12-09 16:50:00 UTC")) do
            @job = ProcessingWindowJob.create!(
              processing_schedule: "0 17 * * * UTC",
              processing_duration: 1.hour,
              run_at:              Time.parse("2015-12-11 17:30:00 UTC")
            )
            @job.start!("server:1")
          end

          assert_predicate @job, :queued?, @job.attributes.ai
          assert_equal Time.parse("2015-12-11 17:30:00 UTC"), @job.reload.run_at
        end

        it "runs a job started in the first second of its processing window" do
          stub_time_now(Time.parse("2015-12-09 16:50:00 UTC")) do
            @job = ProcessingWindowJob.create!(processing_schedule: "0 17 * * * UTC", processing_duration: 1.hour)
          end

          assert_equal Time.parse("2015-12-09 17:00:00 UTC"), @job.run_at

          stub_time_now(Time.parse("2015-12-09 17:00:00.25 UTC")) do
            @job.start!("server:1")
          end

          assert_predicate @job, :running?, @job.attributes.ai
          assert_equal Time.parse("2015-12-09 17:00:00 UTC"), @job.reload.run_at
        end
      end
    end
  end
end

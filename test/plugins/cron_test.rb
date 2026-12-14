require_relative "../test_helper"

module Plugins
  class CronTest < Minitest::Test
    class CronJob < RocketJob::Job
      include RocketJob::Plugins::Cron

      def perform
        "DONE"
      end
    end

    class FailOnceCronJob < RocketJob::Job
      include RocketJob::Plugins::Cron

      def perform
        raise "oh no" if failure_count.zero?
      end
    end

    describe RocketJob::Plugins::Cron do
      before do
        # destroy_all could create new instances
        CronJob.delete_all
        FailOnceCronJob.delete_all

        assert_equal 0, CronJob.count
      end

      after do
        @job.destroy if @job && !@job.new_record?
        CronJob.delete_all
      end

      describe "#create!" do
        it "queues a new job" do
          @job = CronJob.create!(cron_schedule: "0 1 * * *")

          assert_predicate @job, :valid?
          refute_predicate @job, :new_record?
        end

        describe "timezones are supported" do
          it "handles UTC" do
            time = Time.parse("2015-12-09 17:50:05 UTC")
            stub_time_now(time) do
              @job = CronJob.create!(cron_schedule: "0 1 * * * UTC")
            end

            assert_predicate @job, :valid?
            refute_predicate @job, :new_record?
            assert_equal Time.parse("2015-12-10 01:00:00 UTC"), @job.run_at
          end

          it "handles Eastern" do
            time = Time.parse("2015-12-09 17:50:05 UTC")
            stub_time_now(time) do
              @job = CronJob.create!(cron_schedule: "0 1 * * * America/New_York")
            end

            assert_predicate @job, :valid?
            refute_predicate @job, :new_record?
            assert_equal Time.parse("2015-12-10 06:00:00 UTC"), @job.run_at
          end
        end
      end

      describe "#save" do
        it "updates run_at for a new record" do
          @job = CronJob.create!(cron_schedule: "0 1 * * *")

          assert @job.run_at
        end

        it "updates run_at for a modified record" do
          @job = CronJob.create!(cron_schedule: "0 1 * * * UTC")

          assert run_at = @job.run_at
          @job.cron_schedule = "0 2 * * * UTC"

          assert_equal run_at, @job.run_at
          @job.save!

          refute_equal run_at, @job.run_at, @job.attributes
        end
      end

      describe "#valid?" do
        it "allows missing cron schedule" do
          @job = CronJob.new

          assert_predicate @job, :valid?
        end

        it "fails on bad cron schedule" do
          @job = CronJob.new(cron_schedule: "blah")

          refute_predicate @job, :valid?
          assert_equal "Invalid cron_schedule: \"blah\"", @job.errors.messages[:cron_schedule].first
        end

        it "passes on valid cron schedule" do
          @job = CronJob.new(cron_schedule: "0 1 * * *")

          assert_predicate @job, :valid?
        end

        it "fails when another job is queued with the same cron schedule" do
          CronJob.create!(cron_schedule: "0 1 * * *")
          @job = CronJob.new(cron_schedule: "0 1 * * *")

          refute_predicate @job, :valid?
          assert_match(/already queued, running, failed, or paused/, @job.errors.messages[:state].first)
        end

        it "allows another job with the same cron schedule when cron_singleton is false" do
          CronJob.create!(cron_schedule: "0 1 * * *")
          @job = CronJob.new(cron_schedule: "0 1 * * *", cron_singleton: false)

          assert_predicate @job, :valid?
        end
      end

      describe "#start" do
        it "schedules new instance after start" do
          job = CronJob.create!(cron_schedule: "0 1 * * *", cron_after_start: true)

          assert_equal "0 1 * * *", job.cron_schedule
          job.start!

          assert_predicate job, :running?
          assert_nil job.cron_schedule
          assert_equal 2, CronJob.count
          assert scheduled_job = CronJob.last
          assert_predicate scheduled_job, :queued?
          assert_equal "0 1 * * *", scheduled_job.cron_schedule
        end

        it "keeps its cron schedule when the next instance cannot be created, so that a retry schedules it" do
          job = CronJob.create!(cron_schedule: "0 1 * * *")

          job.stub(:create_restart!, ->(**) { raise(ArgumentError, "The next instance is not valid") }) do
            assert_raises(ArgumentError) { job.start! }
          end

          assert_equal "0 1 * * *", CronJob.find(job.id).cron_schedule
          assert_equal 1, CronJob.count

          job.fail!
          job.retry!
          job.start!

          assert_nil CronJob.find(job.id).cron_schedule
          assert_equal 2, CronJob.count
          assert_equal "0 1 * * *", CronJob.where(:id.ne => job.id).first.cron_schedule
        end
      end

      describe "#perform_now" do
        it "neither saves the job nor schedules the next instance, when it schedules it as it starts" do
          @job = CronJob.new(cron_schedule: "0 1 * * *")

          assert_equal "DONE", @job.perform_now
          assert_predicate @job, :completed?
          assert_predicate @job, :new_record?
          assert_equal "0 1 * * *", @job.cron_schedule
          assert_equal 0, CronJob.count
        end

        it "neither saves the job nor schedules the next instance, when it schedules it once the job completes" do
          @job = CronJob.new(cron_schedule: "0 1 * * *", cron_after_start: false)

          assert_equal "DONE", @job.perform_now
          assert_predicate @job, :completed?
          assert_predicate @job, :new_record?
          assert_equal 0, CronJob.count
        end

        it "neither saves a job that fails nor schedules the next instance" do
          @job = FailOnceCronJob.new(cron_schedule: "0 1 * * *", cron_after_start: false)

          assert_raises(RuntimeError) { @job.perform_now }
          assert_predicate @job, :failed?
          assert_predicate @job, :new_record?
          assert_equal 0, FailOnceCronJob.count
        end
      end

      describe "#abort" do
        it "schedules new instance after abort" do
          job = CronJob.create!(cron_schedule: "0 1 * * *", cron_after_start: false)

          assert_equal "0 1 * * *", job.cron_schedule
          job.abort!

          assert_predicate job, :aborted?
          assert_nil job.cron_schedule
          assert_equal 2, CronJob.count
          assert scheduled_job = CronJob.last
          assert_predicate scheduled_job, :queued?
          assert_equal "0 1 * * *", scheduled_job.cron_schedule
        end
      end

      describe "#fail" do
        describe "with cron_schedule" do
          let :job do
            job = FailOnceCronJob.create!(cron_schedule: "0 1 * * *", cron_after_start: false)
            job.start
            assert_raises RuntimeError do
              job.perform_now
            end
            job.reload
            job
          end

          it "allows current cron job instance to fail" do
            assert_predicate job, :failed?
          end

          it "clears out cron_schedule" do
            refute job.cron_schedule
          end

          it "retains run_at" do
            assert job.run_at
          end

          it "schedules a new instance after fail" do
            assert_equal 0, FailOnceCronJob.count
            job

            assert_equal 2, FailOnceCronJob.count
            assert scheduled_job = FailOnceCronJob.last
            assert_predicate scheduled_job, :queued?
            assert_equal "0 1 * * *", scheduled_job.cron_schedule
          end

          it "restarts on retry" do
            job.retry!
            job.perform_now

            assert_predicate job, :completed?
            assert_equal 1, FailOnceCronJob.count, -> { FailOnceCronJob.all.to_a.collect(&:state).to_s }
            assert_equal 1, FailOnceCronJob.queued.count
          end
        end

        describe "without cron_schedule" do
          let :job do
            job = CronJob.create!
            job.start
            job.fail
            job
          end

          it "allows current cron job instance to fail" do
            assert_predicate job, :failed?
          end

          it "has no cron_schedule" do
            refute job.cron_schedule
          end

          it "does not schedule a new instance" do
            assert_equal 0, CronJob.count
            job

            assert_equal 1, CronJob.count
          end
        end
      end

      describe "Fugit" do
        it "properly handles timezones" do
          central = Fugit::Cron.new("0 20 * * 5 America/Chicago").next_time.to_utc_time
          eastern = Fugit::Cron.new("0 20 * * 5 America/New_York").next_time.to_utc_time
          utc     = Fugit::Cron.new("0 20 * * 5 UTC").next_time.to_utc_time

          refute_equal central, eastern
          refute_equal utc, eastern
        end
      end
    end
  end
end

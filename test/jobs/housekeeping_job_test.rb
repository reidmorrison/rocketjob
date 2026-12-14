require_relative "../test_helper"

module Jobs
  class HousekeepingJobTest < Minitest::Test
    class TestJob < RocketJob::Job
      def perform
      end
    end

    describe RocketJob::Jobs::HousekeepingJob do
      include SemanticLogger::Test::Minitest

      before do
        HousekeepingJobTest::TestJob.delete_all
        RocketJob::Jobs::HousekeepingJob.delete_all
        RocketJob::Server.delete_all
      end

      describe "job retention" do
        before do
          job = HousekeepingJobTest::TestJob.new
          stub_time_now(2.days.ago) do
            job.abort!
          end
          job = HousekeepingJobTest::TestJob.new
          stub_time_now(8.days.ago) do
            job.abort!
          end

          job = HousekeepingJobTest::TestJob.new
          stub_time_now(2.days.ago) do
            job.perform_now
            job.save!
          end
          job = HousekeepingJobTest::TestJob.new
          stub_time_now(8.days.ago) do
            job.perform_now
            job.save!
          end

          job = HousekeepingJobTest::TestJob.new
          stub_time_now(2.days.ago) do
            job.fail!
          end
          job = HousekeepingJobTest::TestJob.new
          stub_time_now(15.days.ago) do
            job.fail!
          end

          job = HousekeepingJobTest::TestJob.new
          stub_time_now(400.days.ago) do
            job.pause!
          end
          job = HousekeepingJobTest::TestJob.new
          job.pause!

          HousekeepingJobTest::TestJob.create!(created_at: 15.days.ago)
          HousekeepingJobTest::TestJob.create!

          assert_equal 10, HousekeepingJobTest::TestJob.count, -> { HousekeepingJobTest::TestJob.all.to_a.ai }
        end

        describe "perform" do
          it "destroys jobs" do
            job = RocketJob::Jobs::HousekeepingJob.new
            job.perform_now

            assert_equal 1, HousekeepingJobTest::TestJob.aborted.count, -> { HousekeepingJobTest::TestJob.aborted.to_a.ai }
            assert_equal 1, HousekeepingJobTest::TestJob.completed.count, -> { HousekeepingJobTest::TestJob.completed.to_a.ai }
            assert_equal 1, HousekeepingJobTest::TestJob.failed.count, -> { HousekeepingJobTest::TestJob.failed.to_a.ai }
            assert_equal 2, HousekeepingJobTest::TestJob.paused.count, -> { HousekeepingJobTest::TestJob.paused.to_a.ai }
            assert_equal 2, HousekeepingJobTest::TestJob.queued.count, -> { HousekeepingJobTest::TestJob.queued.to_a.ai }
          end
        end
      end

      describe "zombie cleanup" do
        before do
          server = RocketJob::Server.new
          stub_time_now(1.day.ago) do
            server.started!
          end

          assert_predicate server.reload, :zombie?
          assert_equal 1, RocketJob::Server.count, -> { RocketJob::Server.all.to_a.ai }
        end

        it "removes zombies" do
          job = RocketJob::Jobs::HousekeepingJob.new

          assert job.destroy_zombies
          job.perform_now

          assert_equal 0, RocketJob::Server.count, -> { RocketJob::Server.all.to_a.ai }
        end

        it "leaves zombies" do
          job = RocketJob::Jobs::HousekeepingJob.new(destroy_zombies: false)

          refute job.destroy_zombies
          assert_equal 1, RocketJob::Server.count, -> { RocketJob::Server.all.to_a.ai }
          job.perform_now

          assert_equal 1, RocketJob::Server.count, -> { RocketJob::Server.all.to_a.ai }
        end

        describe "with a job whose class this process does not load" do
          let(:unknown_id) { BSON::ObjectId.new }

          before do
            # Such as a job of another application that shares the database, completed before the retention.
            RocketJob::Job.collection.insert_one(
              "_id" => unknown_id, "_type" => "Not::Loaded::Job", "state" => "completed",
              "created_at" => 9.days.ago, "completed_at" => 8.days.ago
            )
            job = HousekeepingJobTest::TestJob.new
            stub_time_now(8.days.ago) do
              job.perform_now
              job.save!
            end
          end

          after do
            RocketJob::Job.collection.delete_one("_id" => unknown_id)
          end

          it "destroys zombies and the other jobs, and skips it, since its slices cannot be found without its class" do
            events = semantic_logger_events { RocketJob::Jobs::HousekeepingJob.new.perform_now }

            assert_equal 0, RocketJob::Server.count, -> { RocketJob::Server.all.to_a.ai }
            assert_equal 0, HousekeepingJobTest::TestJob.count
            assert_equal 1, RocketJob::Job.collection.count_documents("_id" => unknown_id)
            assert(events.any? { |event| event.message.include?("Not::Loaded::Job") }, -> { events.map(&:message).ai })
          end
        end
      end

      describe "queued_retention" do
        it "destroys only the queued jobs that have been due for longer than the retention" do
          created_before = HousekeepingJobTest::TestJob.create!(created_at: 15.days.ago)
          due_before     = HousekeepingJobTest::TestJob.create!(created_at: 15.days.ago, run_at: 8.days.ago)
          recent         = HousekeepingJobTest::TestJob.create!
          # Such as the next run of a monthly cron job, or a retry that waits.
          scheduled      = HousekeepingJobTest::TestJob.create!(created_at: 15.days.ago, run_at: 1.day.from_now)
          due_since      = HousekeepingJobTest::TestJob.create!(created_at: 15.days.ago, run_at: 1.day.ago)

          RocketJob::Jobs::HousekeepingJob.new(queued_retention: 7.days).perform_now
          kept = HousekeepingJobTest::TestJob.queued.pluck(:id)

          assert_equal [recent, scheduled, due_since].map(&:id).sort, kept.sort
          refute_includes kept, created_before.id
          refute_includes kept, due_before.id
        end
      end
    end
  end
end

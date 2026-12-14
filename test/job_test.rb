require_relative "test_helper"

class JobTest < Minitest::Test
  class SimpleJob < RocketJob::Job
    def perform
    end
  end

  describe RocketJob::Job do
    before do
      @description = "Hello World"
      @job         = SimpleJob.new(description: @description)
      @job2        = SimpleJob.new(description: @description, priority: 52)
    end

    after do
      @job.destroy if @job && !@job.new_record?
      @job2.destroy if @job2 && !@job2.new_record?
    end

    describe "#status" do
      it "return status for a queued job" do
        assert_predicate @job, :queued?
        h = @job.status

        assert_equal :queued, h["state"]
        assert_equal @description, h["description"]
      end

      it "return status for a failed job" do
        @job.start!
        @job.fail!("worker:1234", "oh no")

        assert_predicate @job, :failed?
        h = @job.status

        assert_equal :failed, h["state"]
        assert_equal @description, h["description"]
        assert_equal "RocketJob::JobException", h["exception"]["class_name"], h
        assert_equal "oh no", h["exception"]["message"], h
      end
    end

    describe ".requeue_dead_server" do
      it "requeue jobs from dead workers" do
        assert_equal 52, @job2.priority
        worker_name      = "server:12345"
        @job.worker_name = worker_name
        @job.start!

        assert_predicate @job, :running?, @job.state

        worker_name2      = "server:76467"
        @job2.worker_name = worker_name2
        @job2.start!

        assert_predicate @job2, :valid?
        assert_predicate @job2, :running?, @job2.state
        @job2.save!

        RocketJob::Job.requeue_dead_server(worker_name)
        @job.reload

        assert_predicate @job, :queued?
        assert_nil @job.worker_name

        assert_equal worker_name2, @job2.worker_name
        @job2.reload

        assert_equal worker_name2, @job2.worker_name
        assert_predicate @job2, :running?, @job2.state
        assert_equal worker_name2, @job2.worker_name
      end

      describe "with jobs of a class that this process cannot load" do
        include SemanticLogger::Test::Minitest

        after do
          RocketJob::Job.collection.delete_many(_type: "JobTest::RemovedJob")
        end

        # Returns the id of a job of a class that this process does not have, such as one that a release removed.
        def removed_job(**attributes)
          document = {"_type" => "JobTest::RemovedJob", "created_at" => Time.now}.merge(attributes.stringify_keys)
          RocketJob::Job.collection.insert_one(document).inserted_id
        end

        it "requeues the jobs of the server, and skips the others" do
          # A job that failed, which the failed job retention keeps for days, and that cannot be requeued.
          failed  = removed_job(state: "failed", worker_name: "server:12345:1")
          running = removed_job(state: "running", worker_name: "server:12345:2", started_at: Time.now)
          @job.worker_name = "server:12345:3"
          @job.start!

          events   = semantic_logger_events { RocketJob::Job.requeue_dead_server("server:12345") }
          messages = events.collect(&:message).join("\n")

          assert_predicate @job.reload, :queued?
          assert_includes messages, "#{running} of class JobTest::RemovedJob"
          refute_includes messages, failed.to_s
        end
      end
    end
  end
end

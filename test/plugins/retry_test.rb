require_relative "../test_helper"

module Plugins
  class RetryTest < Minitest::Test
    class RetryJob < RocketJob::Job
      include RocketJob::Plugins::Retry

      # Fails 5 times before succeeding
      def perform
        raise "Oh No" unless rocket_job_failure_count >= 5

        "DONE"
      end
    end

    # Leaves an attribute that is not valid, so that the job cannot be retried, and fails.
    class InvalidRetryJob < RocketJob::Job
      include RocketJob::Plugins::Retry

      def perform
        self.priority = 500
        raise "Oh No"
      end
    end

    class SingletonRetryJob < RocketJob::Job
      include RocketJob::Plugins::Singleton
      include RocketJob::Plugins::Retry

      def perform
        raise "Oh No"
      end
    end

    # Raises a validation error of another document once it is retried, such as an `after_retry` callback that creates
    # a document that is not valid.
    class CallbackRetryJob < RocketJob::Job
      include RocketJob::Plugins::Retry

      after_retry :create_invalid_server

      def perform
        raise "Oh No"
      end

      private

      def create_invalid_server
        RocketJob::Server.create!(name: nil)
      end
    end

    # Raises a validation error of another document before it is retried.
    class BeforeCallbackRetryJob < RocketJob::Job
      include RocketJob::Plugins::Retry

      before_retry :create_invalid_server

      def perform
        raise "Oh No"
      end

      private

      def create_invalid_server
        RocketJob::Server.create!(name: nil)
      end
    end

    describe RocketJob::Plugins::Retry do
      before do
        RocketJob::Job.delete_all
      end

      after do
        @job.delete if @job && !@job.new_record?
      end

      describe "#perform" do
        it "re-queues job on failure" do
          @job = RetryJob.create!

          assert created_at = @job.created_at
          assert_equal 0, @job.failed_at_list.size

          assert_raises RuntimeError do
            @job.perform_now
          end

          assert_predicate @job, :queued?, -> { @job.attributes.ai }

          # Includes failure time
          assert_equal 1, @job.rocket_job_failure_count
          assert failed_at = @job.failed_at_list.first
          assert_operator failed_at, :>=, created_at

          assert next_time = @job.run_at
          assert_operator next_time, :>, failed_at
        end

        it "re-queues until it succeeds" do
          @job = RetryJob.create!

          # 5 retries
          5.times do |i|
            assert_raises RuntimeError do
              @job.perform_now
            end
            assert_predicate @job, :queued?, -> { @job.attributes.ai }
            assert_equal (i + 1), @job.rocket_job_failure_count
          end

          assert_equal 5, @job.rocket_job_failure_count

          # Should succeed on the 6th attempt
          @job.perform_now

          assert_predicate @job, :completed?, -> { @job.attributes.ai }
          assert_equal 5, @job.rocket_job_failure_count
        end

        it "stops re-queueing after limit is reached" do
          @job = RetryJob.create!(retry_limit: 3)

          # 3 attempts are retried
          3.times do |i|
            assert_raises RuntimeError do
              @job.perform_now
            end
            assert_predicate @job, :queued?, -> { @job.attributes.ai }
            assert_equal (i + 1), @job.rocket_job_failure_count
          end

          # Should fail on the 4th attempt
          assert_equal 3, @job.rocket_job_failure_count
          assert_raises RuntimeError do
            @job.perform_now
          end

          assert_predicate @job, :failed?, -> { @job.attributes.ai }
        end

        it "keeps the exception of each failure that it retries, also on the last retry" do
          @job = RetryJob.create!(retry_limit: 3)

          3.times do |i|
            assert_raises RuntimeError do
              @job.perform_now
            end
            assert_predicate @job, :queued?, -> { @job.attributes.ai }

            @job.reload

            assert_equal "RuntimeError", @job.exception&.class_name, "Retry #{i + 1}"
          end
        end

        it "clears the exception when a job whose retries have run out is retried" do
          @job = RetryJob.create!(retry_limit: 1)

          2.times do
            assert_raises RuntimeError do
              @job.perform_now
            end
          end

          assert_predicate @job, :failed?, -> { @job.attributes.ai }
          assert_equal "RuntimeError", @job.exception.class_name

          @job.retry!
          @job.reload

          assert_predicate @job, :queued?, -> { @job.attributes.ai }
          assert_nil @job.exception
        end

        it "clears the exception when a job that still has retries left is retried" do
          @job = RetryJob.create!(retry_limit: 1)

          2.times do
            assert_raises RuntimeError do
              @job.perform_now
            end
          end

          assert_predicate @job, :failed?, -> { @job.attributes.ai }

          # Retries are left again, but the job is retried by hand, such as from Mission Control.
          @job.retry_limit = 5

          assert_equal "RuntimeError", @job.exception.class_name
          assert_predicate @job, :rocket_job_retry_on_fail?

          @job.retry!
          @job.reload

          assert_predicate @job, :queued?, -> { @job.attributes.ai }
          assert_nil @job.exception
        end

        it "keeps the exception of a job whose retry asked for is refused" do
          @job = RetryJob.create!(retry_limit: 0)

          assert_raises(RuntimeError) { @job.perform_now }
          assert_predicate @job, :failed?, -> { @job.attributes.ai }

          @job.priority = 500

          assert_raises(Mongoid::Errors::Validations) { @job.retry! }
          assert_equal "RuntimeError", RetryJob.find(@job.id).exception&.class_name
        end
      end

      describe "a retry that is not valid" do
        it "leaves the job failed, with its exception, and logs an error" do
          @job   = InvalidRetryJob.create!
          logged = []
          error  = @job.logger.stub(:error, ->(message, *) { logged << message }) do
            assert_raises(RuntimeError) { @job.perform_now }
          end

          assert_equal "Oh No", error.message
          assert_predicate @job, :failed?, -> { @job.attributes.ai }
          assert_includes logged.join, "Priority is not included in the list"

          @job.reload

          assert_predicate @job, :failed?, -> { @job.attributes.ai }
          assert_equal "Oh No", @job.exception.message
          assert_predicate @job.completed_at, :present?
          assert_nil @job.run_at
          assert_empty @job.failed_at_list
          assert_equal 1, @job.failure_count
        end

        it "fails the job that a worker runs, rather than leaving it running" do
          @job = InvalidRetryJob.create!
          @job.start!("server:1")

          refute @job.rocket_job_work(RocketJob::Worker.new)
          @job.reload

          assert_predicate @job, :failed?, -> { @job.attributes.ai }
          assert_nil @job.worker_name
          assert_equal "Oh No", @job.exception.message
        end

        it "fails the job when a before_retry callback raises a validation error, logging what is not valid" do
          @job = BeforeCallbackRetryJob.create!
          @job.start!("server:1")
          logged = []

          @job.logger.stub(:error, ->(message, *) { logged << message }) do
            refute @job.rocket_job_work(RocketJob::Worker.new)
          end
          @job.reload

          assert_predicate @job, :failed?, -> { @job.attributes.ai }
          assert_equal "Oh No", @job.exception.message
          assert_empty @job.failed_at_list
          assert_includes logged.join, "since RocketJob::Server is not valid: Name can't be blank"
        end

        it "raises the validation error of an after_retry callback, keeping the retry that was saved" do
          @job = CallbackRetryJob.create!
          @job.start!("server:1")

          error = assert_raises(Mongoid::Errors::Validations) { @job.rocket_job_work(RocketJob::Worker.new) }

          assert_kind_of RocketJob::Server, error.document
          @job.reload

          assert_predicate @job, :queued?, -> { @job.attributes.ai }
          assert_predicate @job.run_at, :present?
          assert_equal 1, @job.failed_at_list.size
        end

        it "fails a singleton job while another instance is queued" do
          @job = SingletonRetryJob.create!
          @job.start!("server:1")
          # Such as when two processes create an instance at the same time, which both pass validation.
          SingletonRetryJob.new.save!(validate: false)

          refute @job.rocket_job_work(RocketJob::Worker.new)
          @job.reload

          assert_predicate @job, :failed?, -> { @job.attributes.ai }
          assert_equal "Oh No", @job.exception.message
          assert_empty @job.failed_at_list
        end
      end
    end
  end
end

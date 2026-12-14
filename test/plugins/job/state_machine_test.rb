require_relative "../../test_helper"

module Plugins
  module Job
    class StateMachineTest < Minitest::Test
      class StateMachineJob < RocketJob::Job
        def perform
        end
      end

      class PausableStateMachineJob < RocketJob::Job
        self.pausable = true

        def perform
        end
      end

      describe RocketJob::Plugins::Job::StateMachine do
        before do
          StateMachineJob.delete_all
          PausableStateMachineJob.delete_all
        end
        let(:job) { StateMachineJob.new }

        describe "#requeue!" do
          it "requeue jobs from dead workers" do
            worker_name     = "server:12345"
            job.worker_name = worker_name
            job.start!

            assert_predicate job, :running?

            job.requeue!(worker_name)
            job.reload

            assert_predicate job, :queued?
            assert_nil job.worker_name
          end
        end

        describe "#requeue" do
          it "requeue jobs from dead workers" do
            worker_name     = "server:12345"
            job.worker_name = worker_name

            assert_predicate job, :valid?, job.errors.messages
            job.start!

            assert_predicate job, :running?, job.state

            job.requeue(worker_name)

            assert_predicate job, :queued?
            assert_nil job.worker_name

            job.reload

            assert_predicate job, :running?
            assert_equal worker_name, job.worker_name
          end
        end

        describe "#after_complete" do
          it "destroy on complete" do
            job.destroy_on_complete = true
            job.perform_now

            assert_predicate job, :completed?, job.state
            assert_equal 0, RocketJob::Job.where(id: job.id).count
          end
        end

        describe "#fail!" do
          it "fail with message" do
            job.start!
            job.fail!("myworker:2323", "oh no")

            assert_predicate job, :failed?
            assert exc = job.exception
            assert_equal "RocketJob::JobException", exc.class_name
            assert_equal "oh no", exc.message
          end

          it "fail with no arguments" do
            job.start!
            job.fail!

            assert_predicate job, :failed?
            assert exc = job.exception
            assert_equal "RocketJob::JobException", exc.class_name
            assert_nil exc.message
            assert_nil exc.worker_name
            assert_equal [], exc.backtrace
          end

          it "fail with exception" do
            job.start!
            exception = RuntimeError.new("Oh no")
            job.fail!("myworker:2323", exception)

            assert_predicate job, :failed?
            assert exc = job.exception
            assert_equal exception.class.name, exc.class_name
            assert_equal exception.message, exc.message
            assert_equal [], exc.backtrace
          end

          it "does not save the exception when the job cannot be saved" do
            job.start!
            job.priority = 500

            assert_raises(Mongoid::Errors::Validations) { job.fail!("myworker:2323", "oh no") }

            saved = StateMachineJob.find(job.id)

            assert_predicate saved, :running?
            assert_nil saved.exception
          end
        end

        describe "#fail" do
          it "saves the exception with the job, rather than at once" do
            job.start!
            job.fail("myworker:2323", "oh no")
            saved = StateMachineJob.find(job.id)

            assert_predicate saved, :running?
            assert_nil saved.exception

            job.save!
            saved = StateMachineJob.find(job.id)

            assert_predicate saved, :failed?
            assert_equal "oh no", saved.exception.message
          end
        end

        describe "#retry!" do
          it "retry failed jobs" do
            worker_name     = "server:12345"
            job.worker_name = worker_name
            job.start!

            assert_predicate job, :running?
            assert_equal worker_name, job.worker_name

            job.fail!(worker_name, "oh no")

            assert_predicate job, :failed?
            assert_equal "oh no", job.exception.message

            job.retry!

            assert_predicate job, :queued?
            assert_nil job.worker_name
            assert_nil job.exception
            assert_nil StateMachineJob.find(job.id).exception
          end

          it "keeps the exception of a job whose retry is refused" do
            job.start!
            job.fail!("server:12345", "oh no")
            job.priority = 500

            assert_raises(Mongoid::Errors::Validations) { job.retry! }

            saved = StateMachineJob.find(job.id)

            assert_predicate saved, :failed?
            assert_equal "oh no", saved.exception&.message
          end
        end

        describe "#resume!" do
          it "resumes a job paused while queued to queued, also one that ran before" do
            job.start!("server:12345")
            job.fail!("server:12345", "oh no")
            job.retry!

            assert_predicate job.started_at, :present?

            job.pause!

            assert_nil job.started_at

            job.resume!

            assert_predicate job.reload, :queued?
          end

          it "resumes a job paused while it ran to running" do
            pausable_job = PausableStateMachineJob.new
            pausable_job.start!("server:12345")
            started_at = pausable_job.started_at
            pausable_job.pause!
            pausable_job.resume!

            assert_predicate pausable_job, :running?
            assert_equal started_at, pausable_job.started_at
          end
        end

        describe ".pause_all" do
          it "pauses the running jobs that can be paused, and leaves the others running" do
            job.start!("server:1")
            pausable_job = PausableStateMachineJob.new
            pausable_job.start!("server:1")
            other_job = StateMachineJob.new
            other_job.start!("server:1")

            RocketJob::Job.pause_all

            assert_predicate job.reload, :running?
            assert_predicate pausable_job.reload, :paused?
            assert_predicate other_job.reload, :running?
          end
        end

        describe "#pausable?" do
          it "when queued" do
            assert_predicate job, :queued?
            assert_predicate job, :pausable?
          end

          it "when paused" do
            job.pause

            assert_predicate job, :paused?
            assert_predicate job, :pausable?
          end
        end
      end
    end
  end
end

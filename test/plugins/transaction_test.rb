require_relative "../test_helper"
require "active_record"

ActiveRecord::Base.configurations = YAML.safe_load(ERB.new(File.read("test/config/database.yml")).result)
ActiveRecord::Base.establish_connection(:test)

ActiveRecord::Schema.define version: 0 do
  create_table :users, force: true do |t|
    t.string :login
  end
end

class User < ActiveRecord::Base
end

module Plugins
  class TransactionTest < Minitest::Test
    class CommitTransactionJob < RocketJob::Job
      # Wrap perform with a transaction, so that it is rolled back on exception.
      include RocketJob::Plugins::Transaction

      field :login, type: String

      def perform
        User.create!(login: login)
      end
    end

    class RollbackTransactionJob < RocketJob::Job
      # Wrap perform with a transaction, so that it is rolled back on exception.
      include RocketJob::Plugins::Transaction

      field :login, type: String

      def perform
        User.create!(login: login)
        raise "This must fail and rollback the transaction"
      end
    end

    class TransactionBeforeBatchJob < RocketJob::Job
      include RocketJob::Plugins::Transaction
      include RocketJob::Batch

      def perform(record)
        record
      end
    end

    class TransactionAfterBatchJob < RocketJob::Job
      include RocketJob::Batch
      include RocketJob::Plugins::Transaction

      def perform(record)
        record
      end
    end

    class TransactionSliceJob < RocketJob::Job
      include RocketJob::Batch
      include RocketJob::Plugins::Transaction

      self.destroy_on_complete = false
      output_category

      # The login whose record raises after it created its user.
      field :fail_on, type: String

      def perform(login)
        User.create!(login: login)
        raise(ArgumentError, "Failed on #{login}") if login == fail_on

        login
      end
    end

    # Its after_slice callback, registered before the plugin, runs outside the transaction, once it committed.
    class OuterAfterSliceJob < RocketJob::Job
      include RocketJob::Batch

      self.destroy_on_complete = false
      output_category

      field :fail_after, type: Mongoid::Boolean

      after_slice :notify

      include RocketJob::Plugins::Transaction

      def perform(login)
        User.create!(login: login)
        login
      end

      private

      def notify
        raise(ArgumentError, "Failed after the slice") if fail_after
      end
    end

    # Its after_slice callback, registered after the plugin, runs within the transaction.
    class InnerAfterSliceJob < RocketJob::Job
      include RocketJob::Batch
      include RocketJob::Plugins::Transaction

      self.destroy_on_complete = false
      output_category

      field :fail_after, type: Mongoid::Boolean

      after_slice :notify

      def perform(login)
        User.create!(login: login)
        login
      end

      private

      def notify
        raise(ArgumentError, "Failed after the slice") if fail_after
      end
    end

    # Its after_slice callback, registered before the plugin, runs outside the transaction, once it committed, and its
    # before_slice callback, registered after the plugin, within the transaction, before any record.
    class OuterAfterInnerBeforeSliceJob < RocketJob::Job
      include RocketJob::Batch

      self.destroy_on_complete = false
      output_category

      field :fail_after, type: Mongoid::Boolean
      field :fail_before, type: Mongoid::Boolean

      after_slice :notify

      include RocketJob::Plugins::Transaction

      before_slice :check

      def perform(login)
        User.create!(login: login)
        login
      end

      private

      def notify
        raise(ArgumentError, "Failed after the slice") if fail_after
      end

      def check
        raise(ArgumentError, "Failed before the slice") if fail_before
      end
    end

    # Counts each user, with the statistics outside the transaction.
    class StatisticsOuterJob < RocketJob::Job
      include RocketJob::Batch
      include RocketJob::Batch::Statistics
      include RocketJob::Plugins::Transaction

      self.destroy_on_complete = false

      field :fail_on, type: String

      def perform(login)
        statistics_inc("users")
        User.create!(login: login)
        raise(ArgumentError, "Failed on #{login}") if login == fail_on
      end
    end

    # Counts each user, with the statistics within the transaction.
    class StatisticsInnerJob < RocketJob::Job
      include RocketJob::Batch
      include RocketJob::Plugins::Transaction
      include RocketJob::Batch::Statistics

      self.destroy_on_complete = false

      field :fail_on, type: String

      def perform(login)
        statistics_inc("users")
        User.create!(login: login)
        raise(ArgumentError, "Failed on #{login}") if login == fail_on
      end
    end

    # Counts each user, with the statistics within the transaction, gathered before an after_slice callback within the
    # transaction that can fail.
    class StatisticsBeforeFailureJob < RocketJob::Job
      include RocketJob::Batch
      include RocketJob::Plugins::Transaction

      after_slice :notify

      include RocketJob::Batch::Statistics

      self.destroy_on_complete = false

      field :fail_after, type: Mongoid::Boolean, default: false

      def perform(login)
        statistics_inc("users")
        User.create!(login: login)
      end

      private

      def notify
        raise(ArgumentError, "Failed after the slice") if fail_after
      end
    end

    # Its before_slice callback, registered after the plugin, runs within the transaction: it creates a user, then stops
    # the job, or halts the slice callbacks, once, as `stop_with` names: "pause" pauses the job, and "abort" throws
    # :abort. Not a field, which a worker reloads, such as once only failed slices are left.
    class StopWithinTransactionJob < RocketJob::Job
      include RocketJob::Batch
      include RocketJob::Plugins::Transaction

      self.destroy_on_complete = false
      output_category

      attr_accessor :stop_with

      before_slice :create_and_stop

      def perform(login)
        User.create!(login: login)
        login
      end

      private

      def create_and_stop
        return unless stop_with

        User.create!(login: "before_slice")
        event          = stop_with
        self.stop_with = nil
        event == "abort" ? throw(:abort) : pause!
      end
    end

    # Its perform rolls back the transaction of its slice at the login that `rollback_on` names, which the transaction
    # rescues, so the slice is done. Counts each user, with the statistics within the transaction.
    class RollbackSliceJob < RocketJob::Job
      include RocketJob::Batch
      include RocketJob::Plugins::Transaction
      include RocketJob::Batch::Statistics

      self.destroy_on_complete = false
      output_category

      field :rollback_on, type: String

      def perform(login)
        statistics_inc("users")
        User.create!(login: login)
        raise(ActiveRecord::Rollback) if login == rollback_on

        login
      end
    end

    # Its around_slice callback, registered after the plugin, runs within the transaction, and rescues the exception of
    # the login that `fail_on` names, which ends the slice, as done.
    class RescueWithinTransactionJob < RocketJob::Job
      include RocketJob::Batch
      include RocketJob::Plugins::Transaction

      self.destroy_on_complete = false
      output_category

      field :fail_on, type: String

      around_slice :rescue_failure

      def perform(login)
        User.create!(login: login)
        raise(ArgumentError, "Failed on #{login}") if login == fail_on

        login
      end

      private

      def rescue_failure
        yield
      rescue ArgumentError
        nil
      end
    end

    # Its perform rolls back the transaction of its slice at the login that `rollback_on` names, which the transaction
    # rescues, so the slice is done. Its after_slice callback, registered before the plugin, runs outside the
    # transaction, and raises once `fail_after` is set.
    class RollbackOuterAfterSliceJob < RocketJob::Job
      include RocketJob::Batch

      self.destroy_on_complete = false
      output_category

      field :rollback_on, type: String
      field :fail_after, type: Mongoid::Boolean

      after_slice :notify

      include RocketJob::Plugins::Transaction

      def perform(login)
        User.create!(login: login)
        raise(ActiveRecord::Rollback) if login == rollback_on

        login
      end

      private

      def notify
        raise(ArgumentError, "Failed after the slice") if fail_after
      end
    end

    # Its around_slice callback, registered before the plugin, runs outside the transaction, and rescues the exception
    # of the login that `fail_on` names, once the transaction rolled back, which ends the slice, as done. Its after_slice
    # callback, registered before both, raises once `fail_after` is set.
    class RescueOutsideTransactionJob < RocketJob::Job
      include RocketJob::Batch

      self.destroy_on_complete = false
      output_category

      field :fail_on, type: String
      field :fail_after, type: Mongoid::Boolean

      after_slice :notify
      around_slice :rescue_failure

      include RocketJob::Plugins::Transaction

      def perform(login)
        User.create!(login: login)
        raise(ArgumentError, "Failed on #{login}") if login == fail_on

        login
      end

      private

      def rescue_failure
        yield
      rescue ArgumentError
        nil
      end

      def notify
        raise(ArgumentError, "Failed after the slice") if fail_after
      end
    end

    # Its around_slice callback, registered after the plugin, runs within the transaction, and rescues the exception of
    # the login that `fail_on` names, which ends the slice, as done. Its after_slice callback, registered after the
    # plugin and before the around_slice callback, runs within the transaction, outside that callback, and raises once
    # `fail_after` is set, which rolls back the transaction.
    class RescueBetweenTransactionJob < RocketJob::Job
      include RocketJob::Batch
      include RocketJob::Plugins::Transaction

      self.destroy_on_complete = false
      output_category

      field :fail_on, type: String
      field :fail_after, type: Mongoid::Boolean

      after_slice :notify
      around_slice :rescue_failure

      def perform(login)
        User.create!(login: login)
        raise(ArgumentError, "Failed on #{login}") if login == fail_on

        login
      end

      private

      def rescue_failure
        yield
      rescue ArgumentError
        nil
      end

      def notify
        raise(ArgumentError, "Failed after the slice") if fail_after
      end
    end

    class TransactionSubclassBatchJob < CommitTransactionJob
      include RocketJob::Batch

      def perform(record)
        record
      end
    end

    describe RocketJob::Plugins::Transaction do
      before do
        User.delete_all
        CommitTransactionJob.delete_all
        RollbackTransactionJob.delete_all
      end

      after do
        @job.destroy if @job && !@job.new_record?
      end

      describe "#rocket_job_transaction" do
        it "is registered" do
          assert(CommitTransactionJob.send(:get_callbacks, :perform).find { |c| c.filter == :rocket_job_transaction })
          assert(RollbackTransactionJob.send(:get_callbacks, :perform).find { |c| c.filter == :rocket_job_transaction })
          refute(RocketJob::Job.send(:get_callbacks, :perform).find { |c| c.filter == :rocket_job_transaction })
        end

        it "wraps each slice of a batch job, whether it is included before or after RocketJob::Batch" do
          [TransactionBeforeBatchJob, TransactionAfterBatchJob, TransactionSubclassBatchJob].each do |klass|
            assert(klass.send(:get_callbacks, :slice).find { |c| c.filter == :rocket_job_slice_transaction }, klass.name)
            refute(klass.send(:get_callbacks, :perform).find { |c| c.filter == :rocket_job_transaction }, klass.name)
          end
        end

        it "keeps wrapping the perform of the class whose subclass is a batch job" do
          assert(CommitTransactionJob.send(:get_callbacks, :perform).find { |c| c.filter == :rocket_job_transaction })
        end
      end

      describe "#perform" do
        it "commits on success" do
          assert_equal 0, User.count
          job = CommitTransactionJob.new(login: "Success")
          job.perform_now

          assert_predicate job, :completed?
          assert_equal 1, User.count
          assert_equal "Success", User.first.login
        end

        it "rolls back on exception" do
          assert_equal 0, User.count
          job = RollbackTransactionJob.new(login: "Bad")
          assert_raises RuntimeError do
            job.perform_now
          end
          assert_predicate job, :failed?
          assert_equal 0, User.count
        end
      end

      describe "a slice of a batch job" do
        after do
          RocketJob::Job.delete_all
        end

        # Fails the job's slice of the users a, b and c, then retries it with the supplied changes.
        def fail_and_retry(job, **changes)
          job.upload do |records|
            %w[a b c].each { |login| records << login }
          end
          # Saved, since an unsaved job keeps its statistics in memory.
          job.save!
          job.start
          job.rocket_job_work(RocketJob::Worker.new, false)

          assert_predicate job, :failed?
          yield if block_given?

          job.assign_attributes(changes)
          job.retry!
          job.rocket_job_work(RocketJob::Worker.new, false)

          assert_predicate job, :completed?, -> { job.as_document.ai }
        end

        it "is not processed again once it failed after its transaction committed" do
          @job = OuterAfterSliceJob.new(fail_after: true)

          fail_and_retry(@job, fail_after: false) do
            assert_equal %w[a b c], User.order(:id).pluck(:login)
          end

          assert_equal %w[a b c], User.order(:id).pluck(:login)
          assert_equal %w[a b c], @job.output.flat_map(&:to_a)
        end

        it "is not processed again once its transaction committed, though a later attempt rolled back before any record" do
          @job = OuterAfterInnerBeforeSliceJob.new(fail_after: true)
          @job.upload do |records|
            %w[a b c].each { |login| records << login }
          end
          @job.start
          @job.rocket_job_work(RocketJob::Worker.new, false)

          assert_predicate @job, :failed?
          assert_equal %w[a b c], User.order(:id).pluck(:login)

          # The retry has no record left to process, and its transaction rolls back.
          @job.assign_attributes(fail_after: false, fail_before: true)
          @job.retry!
          @job.rocket_job_work(RocketJob::Worker.new, false)

          assert_predicate @job, :failed?
          assert_equal "Failed before the slice", @job.input.first.exception.message

          @job.fail_before = false
          @job.retry!
          @job.rocket_job_work(RocketJob::Worker.new, false)

          assert_predicate @job, :completed?, -> { @job.as_document.ai }
          assert_equal %w[a b c], User.order(:id).pluck(:login)
          assert_equal %w[a b c], @job.output.flat_map(&:to_a)
        end

        it "is processed again from its first record once a callback within its transaction failed" do
          @job = InnerAfterSliceJob.new(fail_after: true)

          fail_and_retry(@job, fail_after: false) do
            assert_equal 0, User.count
          end

          assert_equal %w[a b c], User.order(:id).pluck(:login)
          assert_equal %w[a b c], @job.output.flat_map(&:to_a)
        end

        it "counts the statistics of an attempt whose transaction rolled back only once it is retried" do
          [StatisticsOuterJob, StatisticsInnerJob].each do |klass|
            User.delete_all
            @job = klass.new(fail_on: "b")

            fail_and_retry(@job, fail_on: nil) do
              assert_empty @job.reload.statistics, klass.name
            end

            assert_equal({"users" => 3}, @job.reload.statistics, klass.name)
          end
        end

        it "counts the statistics of an attempt whose transaction rolled back once they were gathered only once" do
          @job = StatisticsBeforeFailureJob.new(fail_after: true)

          fail_and_retry(@job, fail_after: false) do
            assert_equal 0, User.count
            assert_empty @job.reload.statistics
          end

          assert_equal %w[a b c], User.order(:id).pluck(:login)
          assert_equal({"users" => 3}, @job.reload.statistics)
        end

        it "is processed again from its first record once it failed, since its transaction rolled back every record" do
          @job = TransactionSliceJob.new(fail_on: "b")
          @job.upload do |records|
            %w[a b c].each { |login| records << login }
          end
          @job.start
          @job.rocket_job_work(RocketJob::Worker.new, false)

          assert_predicate @job, :failed?
          assert_equal 0, User.count
          assert_equal "b", @job.input.first.failed_record

          @job.fail_on = nil
          @job.retry!
          @job.rocket_job_work(RocketJob::Worker.new, false)

          assert_predicate @job, :completed?, -> { @job.as_document.ai }
          assert_equal %w[a b c], User.order(:id).pluck(:login)
          assert_equal %w[a b c], @job.output.flat_map(&:to_a)
        end

        it "is done once a record raised ActiveRecord::Rollback, which rolled back what its records changed" do
          @job = RollbackSliceJob.new(rollback_on: "b")
          @job.upload do |records|
            %w[a b c].each { |login| records << login }
          end
          # Saved, since an unsaved job keeps its statistics in memory.
          @job.save!
          @job.start
          @job.rocket_job_work(RocketJob::Worker.new, false)

          assert_predicate @job, :completed?, -> { @job.as_document.ai }
          assert_equal 0, User.count
          assert_equal 0, @job.input.count
          # As though its perform returned: the results of the records before it are kept, as are their statistics, and
          # the records after it are never processed.
          assert_equal %w[a], @job.output.flat_map(&:to_a)
          assert_equal({"users" => 1}, @job.reload.statistics)
        end

        it "processes none of its records again once it failed outside its transaction, after a record raised ActiveRecord::Rollback" do
          @job = RollbackOuterAfterSliceJob.new(rollback_on: "b", fail_after: true)

          fail_and_retry(@job, rollback_on: nil, fail_after: false) do
            assert_equal 0, User.count
            slice = @job.input.first

            assert_equal "Failed after the slice", slice.exception.message
            assert_nil slice.failed_record, "Has no failed record, as once every record is processed"
          end

          # As though the after_slice callback had not failed: the records after the one that rolled back are never
          # processed, and the records before it keep their output, without what they changed.
          assert_equal 0, User.count
          assert_equal %w[a], @job.output.flat_map(&:to_a)
        end

        it "processes none of its records again once it failed after a callback outside its transaction rescued a record" do
          @job = RescueOutsideTransactionJob.new(fail_on: "b", fail_after: true)

          fail_and_retry(@job, fail_on: nil, fail_after: false) do
            assert_equal 0, User.count
            assert_nil @job.input.first.failed_record
          end

          assert_equal 0, User.count, "Does not process again the records whose transaction rolled back"
          assert_equal %w[a], @job.output.flat_map(&:to_a)
        end

        it "commits what its records changed once a callback within its transaction rescued the exception of a record" do
          @job = RescueWithinTransactionJob.new(fail_on: "b")
          @job.upload do |records|
            %w[a b c].each { |login| records << login }
          end
          @job.start
          @job.rocket_job_work(RocketJob::Worker.new, false)

          assert_predicate @job, :completed?, -> { @job.as_document.ai }
          assert_equal %w[a b], User.order(:id).pluck(:login), "Commits what the records before the slice ended changed"
          assert_equal 0, @job.input.count
        end

        it "processes every record again once a failure within its transaction rolled back the records, after a callback within it rescued a record" do
          @job = RescueBetweenTransactionJob.new(fail_on: "b", fail_after: true)

          fail_and_retry(@job, fail_after: false) do
            assert_equal 0, User.count
            assert_equal "Failed after the slice", @job.input.first.exception.message
          end

          # As though the after_slice callback had not failed: commits what the records before the slice ended changed.
          assert_equal %w[a b], User.order(:id).pluck(:login)
          assert_equal %w[a], @job.output.flat_map(&:to_a)
        end

        it "processes every record again once its commit failed, after a callback within its transaction rescued a record" do
          @job = RescueWithinTransactionJob.new(fail_on: "b")
          @job.upload do |records|
            %w[a b c].each { |login| records << login }
          end
          @job.start
          ActiveRecord::Base.connection.stub(:commit_db_transaction, -> { raise("Commit failed") }) do
            @job.rocket_job_work(RocketJob::Worker.new, false)
          end

          assert_predicate @job, :failed?
          assert_equal 0, User.count

          @job.retry!
          @job.rocket_job_work(RocketJob::Worker.new, false)

          assert_predicate @job, :completed?, -> { @job.as_document.ai }
          assert_equal %w[a b], User.order(:id).pluck(:login), "Commits what the records before the slice ended changed"
        end

        it "rolls back what a before_slice callback changed once it paused the job, and is processed once resumed" do
          @job           = StopWithinTransactionJob.new
          @job.stop_with = "pause"
          @job.upload do |records|
            %w[a b c].each { |login| records << login }
          end
          @job.start
          @job.rocket_job_work(RocketJob::Worker.new, false)

          assert_predicate @job, :paused?
          assert_equal 0, User.count, "Rolls back the user that the callback created"
          assert_equal({"queued" => 1}, @job.slices_left)

          @job.resume!
          @job.rocket_job_work(RocketJob::Worker.new, false)

          assert_predicate @job, :completed?, -> { @job.as_document.ai }
          assert_equal %w[a b c], User.order(:id).pluck(:login)
          assert_equal %w[a b c], @job.output.flat_map(&:to_a)
        end

        it "rolls back what a before_slice callback changed once it halted the slice callbacks, and is processed once retried" do
          @job           = StopWithinTransactionJob.new
          @job.stop_with = "abort"
          @job.upload do |records|
            %w[a b c].each { |login| records << login }
          end
          @job.start
          @job.rocket_job_work(RocketJob::Worker.new, false)

          assert_predicate @job, :failed?
          assert_equal 0, User.count, "Rolls back the user that the callback created"
          assert_equal "RocketJob::Batch::Worker::SliceHalted", @job.input.first.exception.class_name

          @job.retry!
          @job.rocket_job_work(RocketJob::Worker.new, false)

          assert_predicate @job, :completed?, -> { @job.as_document.ai }
          assert_equal %w[a b c], User.order(:id).pluck(:login)
          assert_equal %w[a b c], @job.output.flat_map(&:to_a)
        end
      end
    end
  end
end

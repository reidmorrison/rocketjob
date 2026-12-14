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

    class TransactionSubclassBatchJob < CommitTransactionJob
      include RocketJob::Batch

      def perform(record)
        record
      end
    end

    describe RocketJob::Plugins::Job::Logger do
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
          TransactionSliceJob.delete_all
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
      end
    end
  end
end

require_relative "test_helper"
require "rake"

class UpgradeTest < Minitest::Test
  class SimpleJob < RocketJob::Job
    def perform
    end
  end

  class PausableJob < RocketJob::Job
    self.pausable = true

    def perform
    end
  end

  class BatchJob < RocketJob::Job
    include RocketJob::Batch

    def perform(record)
      record
    end
  end

  class SingletonJob < RocketJob::Job
    include RocketJob::Plugins::Singleton

    def perform
    end
  end

  class SingletonSubJob < SingletonJob
  end

  class OtherSingletonSubJob < SingletonJob
  end

  describe RocketJob::Upgrade do
    before do
      RocketJob::Job.delete_all
      RocketJob::DirmonEntry.delete_all
    end

    # Saves a job in the supplied state, with the supplied attributes, without the state machine or validations, as an
    # earlier version could have saved it.
    def saved(klass, **attributes)
      job = klass.new(**attributes)
      job.save!(validate: false)
      job
    end

    describe ".report" do
      it "says when nothing was found" do
        assert_equal RocketJob::Upgrade::NOTHING_FOUND, RocketJob::Upgrade.report([])
      end

      it "lists each finding, then the schema proposals and what to check in their files" do
        job = saved(SimpleJob, state: :paused, started_at: Time.now)
        RocketJob::DirmonEntry.create!(
          name:              "Imports",
          job_class_name:    BatchJob.name,
          pattern:           "test/files/upgrade/*.csv",
          archive_directory: "/tmp/upgrade_archive",
          properties:        {"input_categories" => [{"name" => "main", "format" => "csv", "allowed_columns" => %w[a]}]}
        )

        report = RocketJob::Upgrade.report

        assert report.start_with?("UpgradeTest::SimpleJob #{job.id} (paused)\n  Check: It was paused while queued"), report
        assert_includes report, "Dirmon entry \"Imports\""
        assert_includes report, "For every category moved to a schema, check its files"
      end
    end

    describe ".v5_jobs" do
      it "lists a batch job whose categories Rocket Job 5 saved" do
        id = BSON::ObjectId.new
        # Rocket Job 5 saved the names of the categories as BSON Symbols.
        RocketJob::Job.collection.insert_one(
          "_id"              => id,
          "_type"            => BatchJob.name,
          "state"            => "completed",
          "input_categories" => [BSON::Symbol::Raw.new("main")]
        )
        modern = BatchJob.create!

        findings = RocketJob::Upgrade.v5_jobs

        assert_equal ["UpgradeTest::BatchJob #{id} (completed)"], findings.map(&:where)
        assert_match(/saved by Rocket Job 5, which Rocket Job 8 cannot read/, findings.first.notes.first)
        refute_includes findings.map(&:where).join, modern.id.to_s
      end
    end

    describe ".paused_jobs" do
      it "lists a paused job that holds the start of an earlier run, and cannot be paused while it runs" do
        job = saved(SimpleJob, state: :paused, started_at: Time.now)

        findings = RocketJob::Upgrade.paused_jobs

        assert_equal ["UpgradeTest::SimpleJob #{job.id} (paused)"], findings.map(&:where)
        assert_match(/Unset its started_at, so that it resumes to queued/, findings.first.notes.first)
      end

      it "leaves out a paused job without a start, and one that can be paused while it runs" do
        saved(SimpleJob, state: :paused)
        saved(PausableJob, state: :paused, started_at: Time.now)
        saved(BatchJob, state: :paused, started_at: Time.now, sub_state: :processing)
        saved(SimpleJob, state: :queued, started_at: Time.now)

        assert_empty RocketJob::Upgrade.paused_jobs
      end

      it "leaves out a paused job whose class cannot be loaded" do
        RocketJob::Job.collection.insert_one("_type" => "UpgradeTest::NoSuchJob", "state" => "paused", "started_at" => Time.now)

        assert_empty RocketJob::Upgrade.paused_jobs
      ensure
        RocketJob::Job.collection.delete_many("_type" => "UpgradeTest::NoSuchJob")
      end
    end

    describe ".singleton_jobs" do
      it "lists a class of Singleton jobs with more than one that is running, queued or paused" do
        queued = saved(SingletonJob, state: :queued)
        paused = saved(SingletonJob, state: :paused)
        saved(SingletonJob, state: :completed)

        findings = RocketJob::Upgrade.singleton_jobs

        assert_equal 1, findings.size
        assert findings.first.where.start_with?("UpgradeTest::SingletonJob: "), findings.first.where
        assert_includes findings.first.where, "#{queued.id} (queued)"
        assert_includes findings.first.where, "#{paused.id} (paused)"
        assert_match(/Abort or destroy all but one of them/, findings.first.notes.first)
      end

      it "lists a class of Singleton jobs with a job that is active while one of its subclass is" do
        queued = saved(SingletonJob, state: :queued)
        paused = saved(SingletonSubJob, state: :paused)

        findings = RocketJob::Upgrade.singleton_jobs

        assert_equal 1, findings.size
        assert findings.first.where.start_with?("UpgradeTest::SingletonJob: "), findings.first.where
        assert_includes findings.first.where, "#{queued.id} (queued)"
        assert_includes findings.first.where, "#{paused.id} (paused, UpgradeTest::SingletonSubJob)"
      end

      it "leaves out a class without an active job of its own, whose subclasses each have one" do
        saved(SingletonSubJob, state: :queued)
        saved(OtherSingletonSubJob, state: :paused)

        assert_empty RocketJob::Upgrade.singleton_jobs
      end

      it "leaves out a class with one active job, and a class that is not a Singleton" do
        saved(SingletonJob, state: :queued)
        saved(SingletonJob, state: :aborted)
        saved(SimpleJob, state: :queued)
        saved(SimpleJob, state: :paused)

        assert_empty RocketJob::Upgrade.singleton_jobs
      end
    end

    describe "rocket_job:upgrade:check" do
      it "loads the application's classes, and those of gems with a Zeitwerk loader, then prints the report" do
        loaded      = []
        application = Object.new
        application.define_singleton_method(:eager_load!) { loaded << :rails }
        rails = Module.new
        rails.define_singleton_method(:application) { application }
        Object.const_set(:Rails, rails)
        # Rails is not loaded in these tests, nor Zeitwerk, which Rails loads.
        loader = Module.new
        loader.define_singleton_method(:eager_load_all) { loaded << :zeitwerk }
        Object.const_set(:Zeitwerk, Module.new).const_set(:Loader, loader)
        rake = Rake.application
        Rake.application = Rake::Application.new
        Rake::Task.define_task(:environment)
        load File.expand_path("../lib/rocket_job/tasks/upgrade.rake", __dir__)

        out, = RocketJob::Upgrade.stub(:report, "The report") do
          capture_io { Rake::Task["rocket_job:upgrade:check"].invoke }
        end

        assert_equal %i[rails zeitwerk], loaded
        assert_equal "The report\n", out
      ensure
        Rake.application = rake
        Object.send(:remove_const, :Rails) if defined?(Rails)
        Object.send(:remove_const, :Zeitwerk) if defined?(Zeitwerk)
      end
    end
  end
end

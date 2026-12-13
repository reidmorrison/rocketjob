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

  class CsvBatchJob < RocketJob::Job
    include RocketJob::Batch

    output_category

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

    # Returns [BSON::ObjectId] the id of a batch job saved as Rocket Job 5 saved it, with the names of its categories as
    # BSON Symbols.
    def saved_by_v5(state: "completed", job_class: BatchJob)
      id = BSON::ObjectId.new
      RocketJob::Job.collection.insert_one(
        "_id"              => id,
        "_type"            => job_class.name,
        "state"            => state,
        "input_categories" => [BSON::Symbol::Raw.new("main")]
      )
      id
    end

    # Returns [Object] the categories that the saved job holds, as the database returns them.
    def saved_input_categories(id)
      RocketJob::Job.collection.find("_id" => id).first["input_categories"]
    end

    # Loads the rake tasks into a new rake application, with a Rails application, and Zeitwerk, that add :rails and
    # :zeitwerk to the supplied Array when they load every class, and yields. Rails is not loaded in these tests, nor
    # Zeitwerk, which Rails loads.
    def with_rake_tasks(loaded)
      application = Object.new
      application.define_singleton_method(:eager_load!) { loaded << :rails }
      rails = Module.new
      rails.define_singleton_method(:application) { application }
      Object.const_set(:Rails, rails)
      loader = Module.new
      loader.define_singleton_method(:eager_load_all) { loaded << :zeitwerk }
      Object.const_set(:Zeitwerk, Module.new).const_set(:Loader, loader)
      rake = Rake.application
      Rake.application = Rake::Application.new
      Rake::Task.define_task(:environment)
      load File.expand_path("../lib/rocket_job/tasks/upgrade.rake", __dir__)
      yield
    ensure
      Rake.application = rake
      Object.send(:remove_const, :Rails) if defined?(Rails)
      Object.send(:remove_const, :Zeitwerk) if defined?(Zeitwerk)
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
        id     = saved_by_v5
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
        assert_match(/Unset its started_at, such as with rocket_job:upgrade:apply, so that it resumes to queued/,
                     findings.first.notes.first)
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

    describe ".apply" do
      let(:entry) do
        RocketJob::DirmonEntry.create!(
          name:              "Imports",
          job_class_name:    BatchJob.name,
          pattern:           "test/files/upgrade/*.csv",
          archive_directory: "/tmp/upgrade_archive",
          properties:        {"input_categories" => [{"name" => "main", "format" => "csv", "allowed_columns" => %w[a]}]}
        )
      end

      it "says when there is nothing to change" do
        assert_equal RocketJob::Upgrade::NOTHING_TO_APPLY, RocketJob::Upgrade.apply([])
      end

      it "shows each change without making it" do
        paused = saved(SimpleJob, state: :paused, started_at: Time.now)
        v5_id  = saved_by_v5
        findings = entry.schema_proposals + RocketJob::Upgrade.paused_jobs + RocketJob::Upgrade.v5_jobs

        out = RocketJob::Upgrade.apply(findings)

        assert out.start_with?("Dirmon entry \"Imports\" #{entry.id}, input category main, in its properties\n  Before: "), out
        assert_includes out, "UpgradeTest::SimpleJob #{paused.id} (paused)\n  Before: "
        assert_includes out, "UpgradeTest::BatchJob #{v5_id} (completed)\n  Before: "
        assert_includes out, "\n  Check: A name that 7.0 cleansed"
        refute_includes out, "Check: It was paused"
        refute_includes out, "Changed."
        assert out.end_with?("Would change 3 of 3. Review each change, then run again with confirm: true, or " \
                             "CONFIRM=true with the rake task, to make them."), out
        assert_equal %w[a], RocketJob::DirmonEntry.find(entry.id).properties["input_categories"].first["allowed_columns"]
        assert RocketJob::Job.find(paused.id).started_at
        assert_equal [:main], saved_input_categories(v5_id)
      end

      it "shows the categories of a job as Rocket Job 5 saved them, and as Rocket Job 7 saves them" do
        saved_by_v5

        before, after = RocketJob::Upgrade.v5_jobs.first.apply(save: false)

        assert_equal({"input_categories" => [:main]}, before)
        assert_equal "main", after["input_categories"].first["name"]
      end

      it "shows the categories of a job whose categories Rocket Job 5 saved as they are, once they were saved since" do
        v5_id    = saved_by_v5
        findings = RocketJob::Upgrade.v5_jobs
        RocketJob::Job.find(v5_id).save!(validate: false)

        before, after = findings.first.apply(save: true)

        assert_equal after, before
        assert_equal "main", after["input_categories"].first["name"]
      end

      it "does not change a job whose categories Rocket Job 5 saved, when its class is no longer a batch job" do
        v5_id = saved_by_v5(job_class: SimpleJob)

        out = RocketJob::Upgrade.apply(RocketJob::Upgrade.v5_jobs, confirm: true)

        assert_includes out, "Not changed: RuntimeError: UpgradeTest::SimpleJob #{v5_id}: Its class is no longer a batch job"
        assert_equal [:main], saved_input_categories(v5_id)
      end

      it "makes each change when confirmed" do
        paused = saved(SimpleJob, state: :paused, started_at: Time.now)
        v5_id  = saved_by_v5
        findings = entry.schema_proposals + RocketJob::Upgrade.paused_jobs + RocketJob::Upgrade.v5_jobs

        out = RocketJob::Upgrade.apply(findings, confirm: true)

        assert_equal 3, out.scan("\n  Changed.").size, out
        assert out.end_with?("Changed 3 of 3."), out
        assert_nil RocketJob::DirmonEntry.find(entry.id).properties["input_categories"].first["allowed_columns"]
        assert_nil RocketJob::Job.find(paused.id).started_at
        assert_equal "main", saved_input_categories(v5_id).first["name"]
        assert_empty RocketJob::Upgrade.paused_jobs
        assert_empty RocketJob::Upgrade.v5_jobs
      end

      it "makes only the changes of the document with the supplied id" do
        paused = saved(SimpleJob, state: :paused, started_at: Time.now)
        findings = entry.schema_proposals + RocketJob::Upgrade.paused_jobs + RocketJob::Upgrade.singleton_jobs

        out = RocketJob::Upgrade.apply(findings, confirm: true, only: paused.id.to_s)

        assert out.start_with?("UpgradeTest::SimpleJob #{paused.id} (paused)\n"), out
        assert out.end_with?("Changed 1 of 1."), out
        assert_equal %w[a], RocketJob::DirmonEntry.find(entry.id).properties["input_categories"].first["allowed_columns"]
        assert_equal RocketJob::Upgrade::NOTHING_TO_APPLY, RocketJob::Upgrade.apply(findings, only: BSON::ObjectId.new)
      end

      it "makes only the changes of the documents with the supplied ids, separated by commas" do
        paused   = saved(SimpleJob, state: :paused, started_at: Time.now)
        findings = entry.schema_proposals + RocketJob::Upgrade.paused_jobs

        out = RocketJob::Upgrade.apply(findings, only: "#{paused.id}, #{entry.id}")

        assert out.end_with?("Would change 2 of 2. Review each change, then run again with confirm: true, or " \
                             "CONFIRM=true with the rake task, to make them."), out
      end

      it "counts a change that fails without making it" do
        saved(SimpleJob, state: :paused, started_at: Time.now)
        findings = entry.schema_proposals + RocketJob::Upgrade.paused_jobs
        entry.properties = {"input_categories" => [{"name" => "other"}]}

        out = RocketJob::Upgrade.apply(findings)

        assert_includes out, "Not changed: ArgumentError: "
        assert_includes out, "Would change 1 of 2."
      end

      it "does not save a queued job that Rocket Job 5 saved once a server started it" do
        id = BSON::ObjectId.new
        RocketJob::Job.collection.insert_one(
          "_id"                  => id,
          "_type"                => CsvBatchJob.name,
          "state"                => "queued",
          "input_categories"     => [BSON::Symbol::Raw.new("main")],
          "tabular_input_format" => "csv",
          "tabular_input_header" => %w[a b]
        )
        findings = RocketJob::SchemaProposal.all.select(&:applicable?)
        RocketJob::Job.collection.update_one({"_id" => id}, {"$set" => {"state" => "running"}})

        out = RocketJob::Upgrade.apply(findings, confirm: true)

        assert_includes out, "It is no longer queued, so it was not changed. Check it again."
        assert_equal [:main], saved_input_categories(id)
      end

      it "saves a queued job that Rocket Job 5 saved before setting a schema proposal in its categories" do
        id = BSON::ObjectId.new
        RocketJob::Job.collection.insert_one(
          "_id"                  => id,
          "_type"                => CsvBatchJob.name,
          "state"                => "queued",
          "input_categories"     => [BSON::Symbol::Raw.new("main")],
          "output_categories"    => [BSON::Symbol::Raw.new("main")],
          "tabular_input_format" => "csv",
          "tabular_input_header" => %w[a b],
          "collect_output"       => true,
          "slice_size"           => 7
        )
        # The schema proposal of the job comes before its finding, so that it is applied first.
        findings = RocketJob::SchemaProposal.all.select(&:applicable?) + RocketJob::Upgrade.v5_jobs

        out = RocketJob::Upgrade.apply(findings, confirm: true)

        assert_equal 2, findings.size
        assert out.end_with?("Changed 2 of 2."), out
        document = RocketJob::Job.collection.find("_id" => id).first

        refute document.key?("tabular_input_header")
        refute document.key?("collect_output")
        job = RocketJob::Job.find(id)

        assert_equal [:main], job.output_categories.map(&:name)
        assert_equal :csv, job.input_category.format
        assert_equal 7, job.input_category.slice_size
        assert_empty RocketJob::Upgrade.v5_jobs
      end

      it "shows a change that fails, and makes the others" do
        resumed  = saved(SimpleJob, state: :paused, started_at: Time.now)
        paused   = saved(SimpleJob, state: :paused, started_at: Time.now)
        findings = RocketJob::Upgrade.paused_jobs
        RocketJob::Job.where(id: resumed.id).update("$set" => {"state" => "running"})

        out = RocketJob::Upgrade.apply(findings, confirm: true)

        assert_includes out, "UpgradeTest::SimpleJob #{resumed.id} (paused)\n  Not changed: RuntimeError: " \
                             "UpgradeTest::SimpleJob #{resumed.id}: It is no longer paused, so it was not changed."
        assert out.end_with?("Changed 1 of 2."), out
        assert_nil RocketJob::Job.find(paused.id).started_at
        assert RocketJob::Job.find(resumed.id).started_at
      end

      it "counts the findings to change by hand" do
        saved(SimpleJob, state: :paused, started_at: Time.now)
        saved(SingletonJob, state: :queued)
        saved(SingletonJob, state: :paused)
        findings = RocketJob::Upgrade.paused_jobs + RocketJob::Upgrade.singleton_jobs

        out = RocketJob::Upgrade.apply(findings)

        assert out.end_with?("1 more to change by hand, such as in the code of a job class: see " \
                             "rocket_job:upgrade:check, or RocketJob::Upgrade.report."), out
      end
    end

    describe "rocket_job:upgrade:check" do
      it "loads the application's classes, and those of gems with a Zeitwerk loader, then prints the report" do
        loaded = []
        out    = nil
        with_rake_tasks(loaded) do
          out, = RocketJob::Upgrade.stub(:report, "The report") do
            capture_io { Rake::Task["rocket_job:upgrade:check"].invoke }
          end
        end

        assert_equal %i[rails zeitwerk], loaded
        assert_equal "The report\n", out
      end
    end

    describe "rocket_job:upgrade:apply" do
      def apply_task(env)
        calls = []
        out   = nil
        apply = lambda do |confirm:, only:|
          calls << [confirm, only]
          "The changes"
        end
        with_rake_tasks(calls) do
          ENV.update(env)
          out, = RocketJob::Upgrade.stub(:apply, apply) do
            capture_io { Rake::Task["rocket_job:upgrade:apply"].invoke }
          end
        end
        [calls, out]
      ensure
        env.each_key { |key| ENV.delete(key) }
      end

      it "loads the application's classes, then shows the changes without making them" do
        calls, out = apply_task("CONFIRM" => nil, "ONLY" => nil)

        assert_equal [:rails, :zeitwerk, [false, nil]], calls
        assert_equal "The changes\n", out
      end

      it "makes the changes with CONFIRM=true, only for the document with the id in ONLY" do
        calls, = apply_task("CONFIRM" => "true", "ONLY" => "abc")

        assert_equal [:rails, :zeitwerk, [true, "abc"]], calls
      end
    end
  end
end

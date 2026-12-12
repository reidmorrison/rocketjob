require_relative "test_helper"
require "tmpdir"

class RailsReloaderTest < Minitest::Test
  # The parts of a Rails application that RocketJob::RailsReloader asks for.
  FakeApplication = Struct.new(:config, :reloader, :executor, :autoloaders)
  FakeConfig      = Struct.new(:eager_load)
  FakeAutoloaders = Struct.new(:main)

  # Loads the job in the supplied file, as the autoloader of a Rails application loads every class, and unloads it, as
  # the autoloader does when the code changed in development, see `Zeitwerk::Loader#eager_load` and `#reload`.
  FakeAutoloader = Struct.new(:file) do
    def eager_load
      load(file)
    end

    def unload
      Object.send(:remove_const, :ReloadableJob) if Object.const_defined?(:ReloadableJob, false)
    end
  end

  # Runs a single pass of #run.
  class OnePassWorker < RocketJob::Worker
    def shutdown?
      @passed
    end

    def wait_for_shutdown?(_timeout = nil)
      @passed = true
      false
    end
  end

  describe RocketJob::RailsReloader do
    let(:dir) { Dir.mktmpdir("rocketjob_reload") }
    let(:job_file) { File.join(dir, "reloadable_job.rb") }
    let(:autoloader) { FakeAutoloader.new(job_file) }
    let(:changed) { [false] }
    let(:check) do
      changed = self.changed
      -> { changed.first }
    end

    # Reloads the code of the application, as `Rails.application.reloader` does in development: before it runs a
    # block, when the code changed, it unloads it, after which the `after_class_unload` callbacks run.
    let(:reloader) do
      loader = autoloader
      check  = self.check
      Class.new(ActiveSupport::Reloader) do
        self.executor = Class.new(ActiveSupport::Executor)
        self.check    = check
        to_run(prepend: true) do
          class_unload! { loader.unload }
        end
      end
    end

    let(:eager_load) { false }
    let(:application) do
      FakeApplication.new(FakeConfig.new(eager_load), reloader, reloader.executor, FakeAutoloaders.new(autoloader))
    end
    let(:rails_reloader) { RocketJob::RailsReloader.new(application) }

    before do
      RocketJob::Job.destroy_all
    end

    after do
      RocketJob::Worker.reloader = nil
      autoloader.unload
      FileUtils.rm_rf(dir)
      RocketJob::Job.destroy_all
    end

    def write_job(result)
      File.write(job_file, <<~RUBY)
        class ReloadableJob < RocketJob::Job
          self.destroy_on_complete = false

          field :result, type: String

          def perform
            self.result = "#{result}"
          end
        end
      RUBY
    end

    # Returns [String] the result of a job that a worker ran.
    def run_job
      id = ReloadableJob.create!.id
      OnePassWorker.new.run
      RocketJob::Job.find(id).result
    end

    describe "a worker" do
      before do
        write_job("before")
        # As the CLI does when it starts.
        autoloader.eager_load
        RocketJob::Worker.reloader = rails_reloader
      end

      it "runs the code of a job class that changed after the server started" do
        assert_equal "before", run_job

        write_job("after")
        changed[0] = true

        # Without loading every class again, the worker would read the job with the class that was unloaded, which
        # Mongoid still holds, and its result would be "before".
        assert_equal "after", run_job
      end
    end

    describe "#wrap" do
      it "runs the block in the application's executor" do
        assert(rails_reloader.wrap { application.executor.active? })
      end

      it "returns the result of the block" do
        assert_equal(42, rails_reloader.wrap { 42 })
      end

      describe "with workers that check for a change at the same time" do
        let(:checks) { Concurrent::Array.new }
        let(:check) do
          checks = self.checks
          lambda do
            checks << :start
            sleep(0.05)
            checks << :finish
            false
          end
        end

        it "checks for a change in one worker at a time" do
          # Built before the threads start, since `let` is not thread safe.
          workers_reloader = rails_reloader
          Array.new(2) { Thread.new { workers_reloader.wrap { nil } } }.each(&:join)

          assert_equal %i[start finish start finish], checks.to_a
        end
      end

      describe "with Rails eager loading" do
        let(:eager_load) { true }

        it "leaves loading every class again to Rails" do
          write_job("before")
          autoloader.eager_load
          rails_reloader
          changed[0] = true
          rails_reloader.wrap { nil }

          refute Object.const_defined?(:ReloadableJob, false), "No class is loaded again after the reload"
        end
      end
    end
  end
end

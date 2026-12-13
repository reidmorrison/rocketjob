require_relative "test_helper"
require "tmpdir"

class RailsReloaderTest < Minitest::Test
  # The parts of a Rails application that RocketJob::RailsReloader asks for.
  FakeApplication = Struct.new(:config, :reloader, :executor, :autoloaders)
  FakeAutoloaders = Struct.new(:main)
  FakeConfig      = Struct.new(:reload_classes_only_on_change)

  # Runs the supplied block once, as another worker might between two steps of a pass, before it runs a block in the
  # supplied executor, after it ran the first `wraps_before` blocks.
  ExecutorAfter = Struct.new(:executor, :before, :wraps_before) do
    def wrap(&)
      if wraps_before.to_i.positive?
        self.wraps_before = wraps_before - 1
      else
        before&.call
        self.before = nil
      end
      executor.wrap(&)
    end
  end

  # Holds a share of the interlock while an executor runs a block, which a reload waits for, as the hook that Rails
  # registers in development, see `Rails::Application::Finisher::InterlockHook`.
  module InterlockHook
    def self.run
      ActiveSupport::Dependencies.interlock.start_running
    end

    def self.complete(_state)
      ActiveSupport::Dependencies.interlock.done_running
    end
  end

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

  # Loads the job as FakeAutoloader does, and counts its loads. Once told to hold, it waits at the next load until it
  # is released, as a slow load would.
  class HeldAutoloader < FakeAutoloader
    attr_reader :loads, :started

    def initialize(file)
      super
      @loads   = 0
      @started = Queue.new
      @release = Queue.new
    end

    def hold
      @hold = true
    end

    def release
      @release << true
    end

    def eager_load
      if @hold
        @hold = false
        @started << true
        @release.pop
      end
      @loads += 1
      super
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
    # block, when the code changed, it unloads it, after which the `after_class_unload` callbacks run. As the file
    # watcher of Rails, it sees each change once.
    let(:reloader) do
      loader  = autoloader
      check   = self.check
      changed = self.changed
      Class.new(ActiveSupport::Reloader) do
        self.executor = Class.new(ActiveSupport::Executor)
        self.check    = check
        to_run(prepend: true) do
          class_unload! do
            changed[0] = false
            loader.unload
          end
        end
      end
    end

    let(:reload_classes_only_on_change) { true }
    let(:executor) { reloader.executor }
    let(:application) do
      config = FakeConfig.new(reload_classes_only_on_change)
      FakeApplication.new(config, reloader, executor, FakeAutoloaders.new(autoloader))
    end
    # Checks for a change in every pass.
    let(:rails_reloader) { RocketJob::RailsReloader.new(application, check_interval: 0) }
    # The monotonic time, in seconds, that `timed_reloader` reads.
    let(:now) { [100.0] }
    # Checks for a change at most once a second, as the reloader that the CLI builds does, by the time in `now`, rather
    # than by the clock.
    let(:timed_reloader) do
      now      = self.now
      reloader = RocketJob::RailsReloader.new(application)
      reloader.define_singleton_method(:monotonic_time) { now.first }
      reloader
    end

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

    # Returns [String] the result of a job that a worker ran, which is saved without its class, as by another process.
    def run_job
      id = RocketJob::Job.create!(_type: "ReloadableJob", destroy_on_complete: false).id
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

      it "reads no job until every class loads again after one failed to load" do
        File.write(job_file, "class ReloadableJob < RocketJob::Job\n  def perform(\nend\n")
        changed[0] = true

        assert_raises(SyntaxError) { rails_reloader.wrap { flunk "Ran a pass after a class failed to load" } }
        # Tries to load every class again before each pass, also when the code did not change again.
        assert_raises(SyntaxError) { rails_reloader.wrap { flunk "Ran a pass while a class is not loaded" } }

        # Rather than read the job with the class that was unloaded, which Mongoid still holds, whose result would be
        # "before", a worker loads every class once the file is fixed.
        write_job("after")

        assert_equal "after", run_job
      end

      describe "when a reload by another worker fails before the pass starts" do
        let(:executor) do
          job_file = self.job_file
          changed  = self.changed
          reloader = self.reloader
          ExecutorAfter.new(
            reloader.executor,
            lambda do
              File.write(job_file, "class ReloadableJob < RocketJob::Job\n  def perform(\nend\n")
              changed[0] = true
              assert_raises(SyntaxError) { reloader.wrap { nil } }
            end,
            # After the block in which the worker looks for a class that failed to load, before the pass.
            1
          )
        end

        it "does not run the pass while a class is not loaded" do
          assert_raises(SyntaxError) { rails_reloader.wrap { flunk "Ran a pass while a class is not loaded" } }
        end
      end

      describe "that checks for a change at most once a second" do
        let(:rails_reloader) { timed_reloader }

        it "runs the code that changed from the first pass that starts a second after the last check" do
          assert_equal "before", run_job

          write_job("after")
          changed[0] = true
          now[0]     = 100.9

          assert_equal "before", run_job

          now[0] = 101.0

          assert_equal "after", run_job
        end

        it "tries to load every class again before each pass after one failed to load, also between checks" do
          File.write(job_file, "class ReloadableJob < RocketJob::Job\n  def perform(\nend\n")
          changed[0] = true

          assert_raises(SyntaxError) { rails_reloader.wrap { flunk "Ran a pass after a class failed to load" } }
          now[0] = 100.5

          assert_raises(SyntaxError) { rails_reloader.wrap { flunk "Ran a pass while a class is not loaded" } }

          write_job("after")

          assert_equal "after", run_job
        end

        describe "when a reload by another worker fails after the pass found every class loaded" do
          let(:executor) do
            job_file = self.job_file
            changed  = self.changed
            reloader = self.reloader
            ExecutorAfter.new(
              reloader.executor,
              lambda do
                File.write(job_file, "class ReloadableJob < RocketJob::Job\n  def perform(\nend\n")
                changed[0] = true
                assert_raises(SyntaxError) { reloader.wrap { nil } }
              end,
              # After the first pass, in which the worker checks for a change, before the next one.
              2
            )
          end

          it "does not run the pass while a class is not loaded" do
            rails_reloader.wrap { nil }
            now[0] = 100.5

            assert_raises(SyntaxError) { rails_reloader.wrap { flunk "Ran a pass while a class is not loaded" } }
          end
        end
      end
    end

    describe "#wrap" do
      it "runs the block in the application's executor" do
        assert(rails_reloader.wrap { application.executor.active? })
      end

      it "returns the result of the block" do
        assert_equal(42, rails_reloader.wrap { 42 })
      end

      it "raises the StopIteration that the block raises" do
        assert_raises(StopIteration) { rails_reloader.wrap { raise StopIteration } }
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

      describe "that checks for a change at most once a second" do
        let(:rails_reloader) { timed_reloader }
        # The time of each check.
        let(:checks) { Concurrent::Array.new }
        let(:check) do
          checks = self.checks
          now    = self.now
          lambda do
            checks << now.first
            false
          end
        end

        it "checks in the first pass, and then in the first pass that starts a second after the last check" do
          [100.0, 100.5, 100.999, 101.0, 101.5, 102.5].each do |at|
            now[0] = at
            rails_reloader.wrap { nil }
          end

          assert_equal [100.0, 101.0, 102.5], checks.to_a
        end

        describe "while another worker checks for a change" do
          let(:checking) { Queue.new }
          let(:release) { Queue.new }
          let(:check) do
            checks   = self.checks
            now      = self.now
            checking = self.checking
            release  = self.release
            lambda do
              checks << now.first
              # Only the first check takes a while.
              if checks.size == 1
                checking << true
                release.pop
              end
              false
            end
          end

          it "makes a pass that starts during the check wait for it, rather than check again or run the code from before it" do
            # Built before the threads start, since `let` is not thread safe.
            workers_reloader = rails_reloader
            first            = Thread.new { workers_reloader.wrap { nil } }
            checking.pop
            begin
              second = Thread.new { workers_reloader.wrap { :ran } }
              Thread.pass until second.stop?

              assert_predicate second, :alive?, "Ran without waiting for the check of another worker"
            ensure
              release << true
              first.join
            end

            assert_equal :ran, second.value
            assert_equal [100.0], checks.to_a
          end

          it "measures the interval from the end of the check, so that the workers that waited for it do not check again" do
            # Built before the threads start, since `let` is not thread safe.
            workers_reloader = rails_reloader
            first            = Thread.new { workers_reloader.wrap { nil } }
            checking.pop
            # As when a check takes longer than a second.
            now[0] = 101.5
            waiting = Array.new(2) { Thread.new { workers_reloader.wrap { nil } } }
            Thread.pass until waiting.all?(&:stop?)
            release << true
            [first, *waiting].each(&:join)

            assert_equal [100.0], checks.to_a

            now[0] = 102.4
            workers_reloader.wrap { nil }

            assert_equal [100.0], checks.to_a, "Checked less than a second after the end of the last check"

            now[0] = 102.5
            workers_reloader.wrap { nil }

            assert_equal [100.0, 102.5], checks.to_a
          end
        end
      end

      describe "while a job that Active Job runs, which reloaded the code, is still running" do
        let(:autoloader) { HeldAutoloader.new(job_file) }

        before do
          executor.register_hook(InterlockHook, outer: true)
          write_job("before")
          autoloader.eager_load
        end

        it "does not reload the code again" do
          # Built before the threads start, since `let` is not thread safe.
          workers_reloader = rails_reloader
          app_reloader     = reloader
          changed          = self.changed
          loads            = autoloader.loads
          performing       = Queue.new
          finish           = Queue.new

          job = Thread.new do
            workers_reloader.wrap do
              # The code changes after the worker checked for a change, before Active Job runs the job, in Rails'
              # reloader, which reloads it, and holds that it needs a reload until the job finishes.
              changed[0] = true
              app_reloader.wrap do
                performing << true
                finish.pop
              end
            end
          end
          performing.pop
          worker = Thread.new { workers_reloader.wrap { :ran } }
          sleep(0.1)
          finish << true
          job.join

          assert_equal :ran, worker.value
          assert_equal loads + 1, autoloader.loads
        end
      end
    end

    describe "where Rails reloads the code before every request" do
      let(:reload_classes_only_on_change) { false }
      let(:checks) { Concurrent::Array.new }
      let(:check) do
        checks = self.checks
        lambda do
          checks << :check
          true
        end
      end

      it "runs the pass in the application's executor, without checking for a change" do
        assert(rails_reloader.wrap { application.executor.active? })
        assert_empty checks
      end

      describe "while a job that Active Job runs reloads the code" do
        let(:autoloader) { HeldAutoloader.new(job_file) }

        before do
          executor.register_hook(InterlockHook, outer: true)
          write_job("before")
          autoloader.eager_load
        end

        it "waits for the reload to finish, rather than reload the code again" do
          # Built before the threads start, since `let` is not thread safe.
          workers_reloader = rails_reloader
          loads            = autoloader.loads
          write_job("after")

          # As Active Job runs a job in Rails' reloader, which here reloads the code each time.
          autoloader.hold
          job = Thread.new { reloader.wrap { nil } }
          # Every class is unloaded, and the reload is under way.
          autoloader.started.pop
          worker = Thread.new { workers_reloader.wrap { ReloadableJob.new.perform } }
          sleep(0.1)
          autoloader.release
          job.join

          assert_equal "after", worker.value
          assert_equal loads + 1, autoloader.loads
        end
      end
    end
  end
end

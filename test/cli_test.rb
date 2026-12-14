require_relative "test_helper"
require "tmpdir"

class CLITest < Minitest::Test
  # A CLI in a Rails application that records the steps of #run that boot Rails, manage servers and start one,
  # rather than take them.
  class RailsCLI < RocketJob::CLI
    def steps
      @steps ||= []
    end

    def run
      RocketJob.stub(:server!, nil) do
        RocketJob::Supervisor.stub(:run, -> { steps << :start_server }) do
          super
        end
      end
      steps
    end

    def rails?
      true
    end

    def setup_environment
    end

    def setup_logger
    end

    def boot_rails
      steps << :boot_rails
    end

    def eager_load_rails
      steps << :eager_load_rails
    end

    def setup_reloader
      steps << :setup_reloader
    end

    def perform_list_servers(_filter)
      steps << :list_servers
    end

    def perform_server_action(_server_name, action)
      steps << action
    end
  end

  # The parts of a Rails application that RocketJob::RailsReloader asks for, in an application that does or does not
  # reload its code.
  RailsApplication = Struct.new(:config, :reloader, :executor, :autoloaders)
  RailsConfig      = Struct.new(:reloading_enabled?, :reload_classes_only_on_change)
  RailsAutoloaders = Struct.new(:main)

  # The parts of a Rails application that RocketJob::CLI#eager_load_rails asks for, which keep the steps that it takes.
  EagerLoadApplication = Struct.new(:config, :steps)
  EagerLoadConfig      = Struct.new(:eager_load, :eager_load_namespaces)

  # Loads itself, as Rails, a framework or engine in `config.eager_load_namespaces`, or every Zeitwerk loader does, by
  # adding its name to the steps.
  EagerLoadable = Struct.new(:name, :steps) do
    def eager_load!
      steps << name
    end

    def eager_load_all
      steps << name
    end
  end

  # As `config.before_eager_load` in a Rails application, which Rails runs with the application before it eager loads.
  ActiveSupport.on_load(:before_eager_load, yield: true) do |application|
    # Not for an application of another test: ActiveSupport runs this hook with every application that a test passes
    # to `run_load_hooks(:before_eager_load, ...)`.
    application.steps << :before_eager_load if application.respond_to?(:steps)
  end

  describe RocketJob::CLI do
    describe "#run" do
      it "loads every class of a Rails application, and reloads the code that changed, before it starts the server" do
        assert_equal %i[boot_rails eager_load_rails setup_reloader start_server], RailsCLI.new([]).run
      end

      it "loads no classes of a Rails application to list the servers" do
        assert_equal %i[boot_rails list_servers], RailsCLI.new(["--list"]).run
      end

      it "loads no classes of a Rails application to stop a server" do
        assert_equal %i[boot_rails stop], RailsCLI.new(["--stop", "worker1"]).run
      end
    end

    describe "#eager_load_rails" do
      let(:steps) { [] }
      let(:zeitwerk_loader) { EagerLoadable.new(:zeitwerk_loaders, steps) }
      let(:rails) { EagerLoadable.new(:rails, steps) }
      let(:namespaces) { [EagerLoadable.new(:active_record, steps), EagerLoadable.new(:engine, steps)] }

      def eager_load_rails(eager_load:)
        application = EagerLoadApplication.new(EagerLoadConfig.new(eager_load, namespaces), steps)
        RocketJob::CLI.stub(:eager_load_jobs, ->(_path) { steps << :rocket_job_jobs }) do
          RocketJob::CLI.new([]).eager_load_rails(application, zeitwerk_loader, rails)
        end
        steps
      end

      it "loads the application as Rails does in production where Rails does not eager load" do
        assert_equal %i[before_eager_load zeitwerk_loaders rails active_record engine rocket_job_jobs],
                     eager_load_rails(eager_load: false)
      end

      it "loads only the Zeitwerk loaders, for any set up after Rails eager loaded, and Rocket Job's own jobs, where Rails eager loaded the application" do
        assert_equal %i[zeitwerk_loaders rocket_job_jobs], eager_load_rails(eager_load: true)
      end
    end

    describe "#setup_reloader" do
      after do
        RocketJob::Worker.reloader = nil
      end

      def application(reloading_enabled:)
        reloader = Class.new(ActiveSupport::Reloader)
        RailsApplication.new(RailsConfig.new(reloading_enabled, true), reloader, reloader.executor, RailsAutoloaders.new)
      end

      it "reloads the code between the jobs of each worker where Rails reloads its code" do
        RocketJob::CLI.new([]).setup_reloader(application(reloading_enabled: true))

        assert_kind_of RocketJob::RailsReloader, RocketJob::Worker.reloader
      end

      it "leaves the workers without a reloader where Rails does not reload its code" do
        RocketJob::CLI.new([]).setup_reloader(application(reloading_enabled: false))

        assert_nil RocketJob::Worker.reloader
      end
    end

    describe "--name" do
      before do
        @server_name = RocketJob::Config.server_name
      end

      after do
        RocketJob::Config.server_name = @server_name
      end

      it "sets the name of this server" do
        RocketJob::CLI.new(["--name", "worker1"])

        assert_equal "worker1", RocketJob::Config.server_name
      end

      it "sets the name of this server, also where the Rails application names it" do
        cli = RailsCLI.new(["--name", "worker1"])
        # As `config.rocket_job.server_name = ...` in the Rails application does, as Rails boots.
        def cli.boot_rails
          RocketJob::Config.server_name = "rails_name"
          super
        end

        cli.run

        assert_equal "worker1", RocketJob::Config.server_name
      end
    end

    describe "with a blank filter, as from an unset variable in the command of a container" do
      before do
        @filters = [RocketJob::Config.include_filter, RocketJob::Config.exclude_filter, RocketJob::Config.where_filter]
      end

      after do
        RocketJob::Config.include_filter, RocketJob::Config.exclude_filter, RocketJob::Config.where_filter = @filters
      end

      it "leaves --include unset" do
        assert_nil RocketJob::CLI.new(["--include", ""]).include_filter
      end

      it "leaves --exclude unset" do
        assert_nil RocketJob::CLI.new(["--exclude", ""]).exclude_filter
      end

      it "leaves --where unset" do
        assert_nil RocketJob::CLI.new(["--where", " "]).where_filter
      end

      it "applies no filter" do
        RocketJob::Config.include_filter = nil
        RocketJob::Config.exclude_filter = nil
        RocketJob::Config.where_filter   = nil

        RocketJob::CLI.new(["--exclude", "", "--where", ""]).override_config

        assert_nil RocketJob::Config.filter
      end
    end

    describe "--version" do
      it "prints the version of Rocket Job, and exits with a success status" do
        error = nil
        out,  = capture_io do
          error = assert_raises(SystemExit) { RocketJob::CLI.new(["--version"]) }
        end

        assert_equal "Rocket Job v#{RocketJob::VERSION}\n", out
        assert_predicate error, :success?
      end
    end

    describe "--help" do
      it "prints the options, and exits with a success status" do
        error = nil
        out,  = capture_io do
          error = assert_raises(SystemExit) { RocketJob::CLI.new(["--help"]) }
        end

        assert_includes out, "--name NAME"
        assert_predicate error, :success?
      end
    end

    describe "#boot_standalone" do
      it "logs the commands of the MongoDB driver at the server's log level, which Mongoid set to its own" do
        previous_level         = SemanticLogger.default_level
        previous_mongoid       = ::Mongoid.logger
        previous_mongo         = ::Mongo::Logger.logger
        log_file               = File.join(Dir.tmpdir, "rocketjob_cli_test.log")
        cli                    = RocketJob::CLI.new(["--quiet", "--log_level", "debug", "--log_file", log_file])
        # As Mongoid does as it loads its configuration, with its default log_level.
        load_config            = ->(*) { ::Mongo::Logger.logger.level = :info }
        SemanticLogger.stub(:add_signal_handler, nil) do
          cli.setup_logger
        end
        Bundler.stub(:require, nil) do
          SemanticLogger.stub(:add_appender, nil) do
            RocketJob::Config.stub(:load!, load_config) do
              RocketJob::CLI.stub(:eager_load_jobs, nil) do
                cli.boot_standalone
              end
            end
          end
        end

        assert_predicate ::Mongo::Logger.logger, :debug?
      ensure
        SemanticLogger.default_level = previous_level
        ::Mongoid.logger             = previous_mongoid
        ::Mongo::Logger.logger       = previous_mongo
      end

      it "requires the gems of the bundle in its default group, and in the group of the environment" do
        groups   = nil
        log_file = File.join(Dir.tmpdir, "rocketjob_cli_test.log")
        cli      = RocketJob::CLI.new(["--quiet", "--environment", "production", "--log_file", log_file])
        Bundler.stub(:require, ->(*args) { groups = args }) do
          SemanticLogger.stub(:add_appender, nil) do
            RocketJob::Config.stub(:load!, nil) do
              RocketJob::CLI.stub(:eager_load_jobs, nil) do
                cli.boot_standalone
              end
            end
          end
        end

        assert_equal [:default, "production"], groups
      end

      it "stops as it starts when a gem of the bundle cannot be loaded, whose LoadError Bundler before 2.6 raises as it is" do
        error    = LoadError.new("cannot load such file -- native_extension")
        log_file = File.join(Dir.tmpdir, "rocketjob_cli_test.log")
        cli      = RocketJob::CLI.new(["--quiet", "--environment", "production", "--log_file", log_file])
        loaded   = false
        raised   = Bundler.stub(:require, ->(*) { raise(error) }) do
          RocketJob::Config.stub(:load!, ->(*) { loaded = true }) do
            assert_raises(LoadError) { cli.boot_standalone }
          end
        end

        assert_same error, raised
        refute loaded, "Must not load the configuration of a server that cannot start"
      end
    end

    describe "#write_pidfile" do
      it "writes the id of this process" do
        pidfile = File.join(Dir.tmpdir, "rocketjob_cli_test_#{Process.pid}.pid")
        RocketJob::CLI.new(["--pidfile", pidfile]).write_pidfile

        assert_equal "#{Process.pid}\n", File.read(pidfile)
      ensure
        FileUtils.rm_f(pidfile)
      end
    end
  end
end

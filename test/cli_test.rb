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
      it "loads the classes of every Zeitwerk loader" do
        zeitwerk_loader = Minitest::Mock.new
        zeitwerk_loader.expect(:eager_load_all, nil)
        RocketJob::CLI.new([]).eager_load_rails(zeitwerk_loader)

        zeitwerk_loader.verify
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
      it "sets the name of this server" do
        previous = RocketJob::Config.server_name
        RocketJob::CLI.new(["--name", "worker1"])

        assert_equal "worker1", RocketJob::Config.server_name
      ensure
        RocketJob::Config.server_name = previous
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

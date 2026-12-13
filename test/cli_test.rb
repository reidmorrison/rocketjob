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

    def disable_rails_reloading
      steps << :disable_rails_reloading
    end

    def perform_list_servers(_filter)
      steps << :list_servers
    end

    def perform_server_action(_server_name, action)
      steps << action
    end
  end

  describe RocketJob::CLI do
    describe "#run" do
      it "loads every class of a Rails application and keeps them loaded, before it starts the server" do
        assert_equal %i[boot_rails eager_load_rails disable_rails_reloading start_server], RailsCLI.new([]).run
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

    describe "#disable_rails_reloading" do
      it "stops Rails' reloader from reloading code" do
        reloader    = Struct.new(:check).new(-> { true })
        application = Struct.new(:reloader).new(reloader)
        RocketJob::CLI.new([]).disable_rails_reloading(application)

        refute reloader.check.call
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

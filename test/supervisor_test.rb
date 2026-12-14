require_relative "test_helper"

class SupervisorTest < Minitest::Test
  describe RocketJob::Supervisor do
    let(:server) { RocketJob::Server.create! }
    let(:supervisor) { RocketJob::Supervisor.new(server) }

    before do
      RocketJob::Server.destroy_all
      reset_supervisor_state
    end

    after do
      RocketJob::Server.destroy_all
      reset_supervisor_state
    end

    # The shutdown / event indicators are class level instance variables shared
    # across the process, so reset them between tests to keep them isolated.
    def reset_supervisor_state
      RocketJob::Supervisor.instance_variable_get(:@shutdown).reset
      RocketJob::Supervisor.instance_variable_get(:@event).reset
    end

    describe "#initialize" do
      it "retains the supplied server" do
        assert_equal server, supervisor.server
      end

      it "creates a worker pool for the server" do
        assert_instance_of RocketJob::WorkerPool, supervisor.worker_pool
        assert_equal server.name, supervisor.worker_pool.server_name
      end
    end

    describe "#synchronize" do
      it "yields the supplied block" do
        called = false
        supervisor.synchronize { called = true }

        assert called
      end

      it "returns the value of the block" do
        assert_equal(42, supervisor.synchronize { 42 })
      end
    end

    describe "#server?" do
      it "is every server when the event names none" do
        assert_predicate supervisor, :server?
      end

      it "is this server by its id, as an id or as a String" do
        assert supervisor.server?(server_id: server.id)
        assert supervisor.server?(server_id: server.id.to_s)
        refute supervisor.server?(server_id: "000000000000000000000000")
      end

      it "is this server by its name" do
        assert supervisor.server?(name: server.name)
        refute supervisor.server?(name: "other:1")
      end
    end

    describe "#worker" do
      it "returns the living worker with the id" do
        worker = Struct.new(:id, :alive?).new(3, true)
        supervisor.worker_pool.workers << worker

        assert_same worker, supervisor.worker(3)
      end

      it "returns nil for a worker that is not alive, or not found, or without an id" do
        supervisor.worker_pool.workers << Struct.new(:id, :alive?).new(3, false)

        assert_nil supervisor.worker(3)
        assert_nil supervisor.worker(4)
        assert_nil supervisor.worker(nil)
      end
    end

    describe "#stop!" do
      it "stops a running server" do
        server.started!

        assert_predicate server, :running?

        pool = Minitest::Mock.new
        pool.expect(:stop, nil)
        pool.expect(:join, true)
        supervisor.instance_variable_set(:@worker_pool, pool)

        supervisor.stop!

        assert_predicate server, :stopping?
        pool.verify
      end

      it "does not stop a server that cannot be stopped" do
        server.started!
        server.stop!

        assert_predicate server, :stopping?
        refute_predicate server, :may_stop?

        pool = Minitest::Mock.new
        pool.expect(:stop, nil)
        pool.expect(:join, true)
        supervisor.instance_variable_set(:@worker_pool, pool)

        supervisor.stop!

        assert_predicate server, :stopping?
        pool.verify
      end

      it "waits and refreshes the server while workers are still running" do
        server.started!

        pool = Minitest::Mock.new
        pool.expect(:stop, nil)
        pool.expect(:join, false)
        pool.expect(:living_count, 2)
        pool.expect(:join, true)
        supervisor.instance_variable_set(:@worker_pool, pool)

        supervisor.stop!

        assert_equal 2, server.reload.heartbeat.workers
        pool.verify
      end
    end

    # Runs the supplied block with the event listener and subscribers stubbed out
    # so that #run does not start real threads or block waiting on MongoDB events.
    def stub_run_environment(&block)
      yielder      = ->(_server, &blk) { blk.call }
      bare_yielder = ->(&blk) { blk.call }
      RocketJob::Event.stub(:listener, nil) do
        RocketJob::Subscribers::Server.stub(:subscribe, yielder) do
          RocketJob::Subscribers::Worker.stub(:subscribe, yielder) do
            RocketJob::Subscribers::Logger.stub(:subscribe, bare_yielder, &block)
          end
        end
      end
    end

    describe ".run" do
      # Runs Supervisor.run as the rocketjob command does, without trapping the signals of the test process, or
      # running a server: returns the server that it ran.
      def run_supervisor
        ran = nil
        RocketJob::Supervisor.stub(:register_signal_handlers, nil) do
          RocketJob::Supervisor.stub(:new, ->(server) { Struct.new(:run).new(ran = server) }) do
            RocketJob::Supervisor.run
          end
        end
        ran
      end

      it "replaces the server of the same name that was killed before it could remove itself" do
        zombie = RocketJob::Server.create!(
          name:      RocketJob::Config.server_name,
          state:     :running,
          heartbeat: RocketJob::Heartbeat.new(updated_at: 5.minutes.ago)
        )

        ran = run_supervisor

        assert_equal RocketJob::Config.server_name, ran.name
        refute_equal zombie.id, ran.id
        refute_predicate RocketJob::Server.where(id: zombie.id), :exists?, "Expected the zombie server to be destroyed"
      end

      it "does not start when a server of the same name is running" do
        live = RocketJob::Server.create!(
          name:      RocketJob::Config.server_name,
          state:     :running,
          heartbeat: RocketJob::Heartbeat.new(updated_at: Time.now)
        )

        error = assert_raises(ArgumentError) { run_supervisor }

        assert_includes error.message, RocketJob::Config.server_name
        assert_predicate RocketJob::Server.where(id: live.id), :exists?, "Must not destroy a running server"
      end
    end

    describe "#run" do
      it "starts the server and supervises the pool" do
        supervise_called = false
        stop_called      = false

        stub_run_environment do
          supervisor.stub(:supervise_pool, -> { supervise_called = true }) do
            supervisor.stub(:stop!, -> { stop_called = true }) do
              supervisor.run
            end
          end
        end

        assert supervise_called, "Expected supervise_pool to be invoked"
        assert stop_called, "Expected stop! to be invoked"
        assert_predicate server.reload, :running?
      end

      describe "when another server destroys its server" do
        include SemanticLogger::Test::Minitest

        it "goes down without an error, and without waiting for its workers" do
          stop_called = false
          events      = semantic_logger_events do
            stub_run_environment do
              # As when another server destroys this one as a zombie, before this one refreshes its heartbeat.
              destroyed = lambda do
                RocketJob::Server.where(id: server.id).delete
                server.refresh(0)
              end
              supervisor.stub(:supervise_pool, destroyed) do
                supervisor.stub(:stop!, -> { stop_called = true }) do
                  supervisor.run
                end
              end
            end
          end

          refute stop_called, "Expected no wait for the workers, whose jobs the other server requeued"
          assert(events.any? { |event| event.message == "Server has been destroyed. Going down hard!" })
        end
      end

      describe "when an unexpected exception occurs" do
        include SemanticLogger::Test::Minitest

        # Returns [Mongo::Error::NoServerAvailable] the error that MongoDB raises when it cannot be reached.
        def unreachable
          Mongo::Error::NoServerAvailable.new(Mongo::ServerSelector.primary, nil, "No server is available")
        end

        it "stops the workers as a shutdown does, logs the exception and raises it" do
          stopped = false
          error   = nil
          events  = semantic_logger_events(silence: :error) do
            stub_run_environment do
              supervisor.stub(:supervise_pool, -> { raise "boom" }) do
                supervisor.worker_pool.stub(:stop, -> { stopped = true }) do
                  # So that the rocketjob command exits with a failure status.
                  error = assert_raises(RuntimeError) { supervisor.run }
                end
              end
            end
          end

          assert_equal "boom", error.message
          assert stopped, "Expected the workers to be stopped"
          assert_predicate server.reload, :stopping?
          logged = events.find { |event| event.level == :error }

          assert_equal "RocketJob::Server is stopping due to an exception", logged.message
          assert_same error, logged.exception
        end

        it "keeps its subscribers to the events of its server, workers and log level while its workers finish" do
          names      = [RocketJob::Subscribers::Server, RocketJob::Subscribers::Worker, RocketJob::Subscribers::Logger].
                       collect(&:event_name)
          subscribed = nil
          original   = RocketJob::Event.instance_variable_get(:@subscribers)
          RocketJob::Event.instance_variable_set(:@subscribers, Concurrent::Map.new { Concurrent::Array.new })
          # The workers finish their jobs while the supervisor waits for them.
          finished = lambda do |*|
            subscribers = RocketJob::Event.instance_variable_get(:@subscribers)
            subscribed  = names.select { |name| subscribers[name].any? }
            true
          end
          semantic_logger_events(silence: :error) do
            RocketJob::Event.stub(:listener, nil) do
              supervisor.stub(:supervise_pool, -> { raise "boom" }) do
                supervisor.worker_pool.stub(:join, finished) do
                  assert_raises(RuntimeError) { supervisor.run }
                end
              end
            end
          end

          assert_equal names, subscribed
        ensure
          RocketJob::Event.instance_variable_set(:@subscribers, original)
        end

        it "stops the workers, and raises its exception, also when MongoDB cannot be reached to update the server" do
          failure = unreachable
          stopped = false
          joins   = [false, true]
          error   = nil
          events  = semantic_logger_events do
            stub_run_environment do
              supervisor.stub(:supervise_pool, -> { raise failure }) do
                server.stub(:stop!, -> { raise unreachable }) do
                  server.stub(:refresh, ->(_count) { raise unreachable }) do
                    supervisor.worker_pool.stub(:stop, -> { stopped = true }) do
                      supervisor.worker_pool.stub(:join, ->(*) { joins.shift }) do
                        error = assert_raises(Mongo::Error::NoServerAvailable) { supervisor.run }
                      end
                    end
                  end
                end
              end
            end
          end

          assert_same failure, error
          assert stopped, "Expected the workers to be stopped"
          assert_empty joins, "Expected it to wait until the workers finished"
          failures = events.select { |event| event.exception.is_a?(Mongo::Error::NoServerAvailable) }

          assert_equal 3, failures.size, "Expected the exception, and the failure to stop and to refresh the server"
        end

        it "goes down hard, raising its exception, when its server is destroyed while its workers finish their jobs" do
          joins  = 0
          error  = nil
          events = semantic_logger_events do
            stub_run_environment do
              # An exception stops the server after another server destroyed it as a zombie, which requeued its jobs.
              destroyed = lambda do
                RocketJob::Server.where(id: server.id).delete
                raise "boom"
              end
              supervisor.stub(:supervise_pool, destroyed) do
                supervisor.worker_pool.stub(:join, ->(*) { (joins += 1) > 1 }) do
                  error = assert_raises(RuntimeError) { supervisor.run }
                end
              end
            end
          end

          assert_equal "boom", error.message
          assert_equal 1, joins, "Expected no further wait for the workers, whose jobs the other server requeued"
          assert(events.any? { |event| event.message == "Server has been destroyed. Going down hard!" })
        end
      end
    end

    describe "#supervise_pool" do
      it "returns immediately when already shutting down" do
        RocketJob::Supervisor.shutdown!

        pool = Minitest::Mock.new
        supervisor.instance_variable_set(:@worker_pool, pool)

        supervisor.supervise_pool

        # No interactions expected with the worker pool.
        pool.verify
      end

      it "prunes and rebalances while the server is running" do
        server.started!

        pool = Minitest::Mock.new
        pool.expect(:prune, 0)
        pool.expect(:rebalance, 0, [server.max_workers, true])
        pool.expect(:living_count, 3)
        supervisor.instance_variable_set(:@worker_pool, pool)

        RocketJob::Supervisor.stub(:wait_for_event, ->(_timeout) { RocketJob::Supervisor.shutdown! }) do
          supervisor.supervise_pool
        end

        assert_equal 3, server.reload.heartbeat.workers
        pool.verify
      end

      it "stops the pool while the server is paused" do
        server.started!
        server.pause!

        assert_predicate server, :paused?

        pool = Minitest::Mock.new
        pool.expect(:stop, nil)
        pool.expect(:prune, 0)
        pool.expect(:living_count, 0)
        supervisor.instance_variable_set(:@worker_pool, pool)

        RocketJob::Supervisor.stub(:wait_for_event, ->(_timeout) { RocketJob::Supervisor.shutdown! }) do
          supervisor.supervise_pool
        end

        pool.verify
      end

      it "refreshes the heartbeat when the server is neither running nor paused" do
        server.started!
        server.stop!

        assert_predicate server, :stopping?

        pool = Minitest::Mock.new
        pool.expect(:living_count, 0)
        supervisor.instance_variable_set(:@worker_pool, pool)

        RocketJob::Supervisor.stub(:wait_for_event, ->(_timeout) { RocketJob::Supervisor.shutdown! }) do
          supervisor.supervise_pool
        end

        pool.verify
      end
    end

    describe ".shutdown?" do
      it "is false until a shutdown is requested" do
        refute_predicate RocketJob::Supervisor, :shutdown?
      end

      it "is true once a shutdown is requested" do
        RocketJob::Supervisor.shutdown!

        assert_predicate RocketJob::Supervisor, :shutdown?
      end
    end

    describe ".shutdown!" do
      it "sets the shutdown indicator and signals an event" do
        RocketJob::Supervisor.shutdown!

        assert_predicate RocketJob::Supervisor, :shutdown?
        assert_predicate RocketJob::Supervisor.instance_variable_get(:@event), :set?
      end
    end

    describe ".event!" do
      it "signals a pending event without requesting shutdown" do
        RocketJob::Supervisor.event!

        assert_predicate RocketJob::Supervisor.instance_variable_get(:@event), :set?
        refute_predicate RocketJob::Supervisor, :shutdown?
      end
    end

    describe ".wait_for_event" do
      it "returns immediately when an event is already set" do
        RocketJob::Supervisor.event!
        elapsed = time_block { RocketJob::Supervisor.wait_for_event(5) }

        assert_operator elapsed, :<, 1, "Expected to return immediately, took #{elapsed}s"
      end

      it "resets the event after waiting" do
        RocketJob::Supervisor.event!
        RocketJob::Supervisor.wait_for_event(1)

        refute_predicate RocketJob::Supervisor.instance_variable_get(:@event), :set?
      end

      it "waits for the timeout when no event is set" do
        elapsed = time_block { RocketJob::Supervisor.wait_for_event(0.2) }

        assert_operator elapsed, :>=, 0.2, "Expected to wait for the timeout, took #{elapsed}s"
      end
    end

    describe ".register_signal_handlers" do
      it "installs handlers that request a shutdown" do
        handlers = {}
        Signal.stub(:trap, ->(signal, &block) { handlers[signal] = block }) do
          RocketJob::Supervisor.send(:register_signal_handlers)
        end

        assert handlers["SIGTERM"], "Expected a SIGTERM handler"
        assert handlers["INT"], "Expected an INT handler"

        handlers.each_value do |handler|
          RocketJob::Supervisor.instance_variable_get(:@shutdown).reset
          handler.call
          # The handler requests the shutdown from a separate thread.
          50.times do
            break if RocketJob::Supervisor.shutdown?

            sleep(0.01)
          end

          assert_predicate RocketJob::Supervisor, :shutdown?, "Expected the handler to request a shutdown"
        end
      end

      it "warns rather than raising when handlers cannot be installed" do
        Signal.stub(:trap, ->(*) { raise "cannot trap" }) do
          # Should rescue the error internally rather than propagating it.
          RocketJob::Supervisor.send(:register_signal_handlers)
        end
        pass
      end
    end

    def time_block
      start = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      yield
      Process.clock_gettime(Process::CLOCK_MONOTONIC) - start
    end
  end
end

require_relative "../test_helper"

module Server
  class ModelTest < Minitest::Test
    describe RocketJob::Server::Model do
      before do
        RocketJob::Server.destroy_all
      end

      after do
        RocketJob::Server.destroy_all
      end

      # Builds a persisted server in the supplied state, optionally with a stale heartbeat, or created long ago.
      def create_server(name:, state:, heartbeat_at: Time.now, created_at: nil)
        server           = RocketJob::Server.new(name: name, state: state)
        server.id        = BSON::ObjectId.from_time(created_at) if created_at
        server.heartbeat = RocketJob::Heartbeat.new(updated_at: heartbeat_at) if heartbeat_at
        server.save!
        server
      end

      describe ".counts_by_state" do
        it "is empty when there are no servers" do
          assert_equal({}, RocketJob::Server.counts_by_state)
        end

        it "returns the number of servers in each state" do
          create_server(name: "a", state: :running)
          create_server(name: "b", state: :running)
          create_server(name: "c", state: :paused)

          counts = RocketJob::Server.counts_by_state

          assert_equal 2, counts[:running]
          assert_equal 1, counts[:paused]
        end
      end

      describe "#zombie?" do
        it "is false for a server that is starting" do
          server = create_server(name: "starting", state: :starting, heartbeat_at: nil)

          refute_predicate server, :zombie?
        end

        it "is true for a server that has been starting for longer than the heartbeats that it would miss" do
          server = create_server(name: "starting", state: :starting, heartbeat_at: nil, created_at: 5.minutes.ago)

          assert_predicate server, :zombie?
        end

        it "is true for a running server with no heartbeat" do
          server = create_server(name: "no-beat", state: :running, heartbeat_at: nil)

          assert_predicate server, :zombie?
        end

        it "is true for a running server whose heartbeat is stale" do
          server = create_server(name: "stale", state: :running, heartbeat_at: 5.minutes.ago)

          assert_predicate server, :zombie?
        end

        it "is false for a running server with a recent heartbeat" do
          server = create_server(name: "fresh", state: :running, heartbeat_at: Time.now)

          refute_predicate server, :zombie?
        end
      end

      describe ".zombies" do
        it "returns only servers with stale or missing heartbeats" do
          create_server(name: "alive", state: :running, heartbeat_at: Time.now)
          stale = create_server(name: "stale", state: :running, heartbeat_at: 5.minutes.ago)

          zombie_names = RocketJob::Server.zombies.collect(&:name)

          assert_includes zombie_names, stale.name
          refute_includes zombie_names, "alive"
        end

        it "returns a server that has been starting for longer than the heartbeats that it would miss" do
          create_server(name: "starting", state: :starting, heartbeat_at: nil)
          stuck = create_server(name: "stuck", state: :starting, heartbeat_at: nil, created_at: 5.minutes.ago)

          assert_equal [stuck.name], RocketJob::Server.zombies.collect(&:name)
        end

        it "returns a server that never finished starting as soon as it is a zombie" do
          now     = Time.now
          started = (now - RocketJob::Server.zombie_seconds).to_i
          server  = RocketJob::Server.new(name: "host:1", state: :starting)
          # An id of the first second in which it is a zombie, whose other bytes are not zero, as those of a real id.
          server.id = BSON::ObjectId.from_data([started].pack("N") + ("\x01" * 8))
          server.save!

          Time.stub(:now, now) do
            assert_predicate server, :zombie?
            assert_equal [server.id], RocketJob::Server.zombies.collect(&:id)
          end
        end
      end

      describe "#destroy" do
        after do
          RocketJob::Job.delete_all
        end

        it "requeues the jobs of the server, as when it stops, also once another server removed its document" do
          server = create_server(name: "host:1", state: :running)
          job    = RocketJob::Jobs::SimpleJob.create!(state: :running, started_at: Time.now, worker_name: "host:1:2")
          # As when another server destroyed it as a zombie, after which its workers took a job, and it went down hard.
          RocketJob::Server.where(id: server.id).delete

          server.destroy

          assert_predicate job.reload, :queued?
        end
      end

      describe ".create_replacing_zombie!" do
        after do
          RocketJob::Job.delete_all
        end

        it "creates a server" do
          server = RocketJob::Server.create_replacing_zombie!(name: "new:1")

          assert_predicate server, :persisted?
          assert_equal ["new:1"], RocketJob::Server.all.collect(&:name)
        end

        it "replaces a zombie server of the same name, and requeues its jobs" do
          zombie = create_server(name: "host:1", state: :running, heartbeat_at: 5.minutes.ago)
          job    = RocketJob::Jobs::SimpleJob.create!(state: :running, started_at: Time.now, worker_name: "host:1:3")

          server = RocketJob::Server.create_replacing_zombie!(name: "host:1")

          assert_equal [server.id], RocketJob::Server.where(name: "host:1").collect(&:id)
          refute_equal zombie.id, server.id
          assert_predicate job.reload, :queued?
        end

        it "replaces a server of the same name that never finished starting, such as one killed as it started" do
          stuck = create_server(name: "host:1", state: :starting, heartbeat_at: nil, created_at: 5.minutes.ago)

          server = RocketJob::Server.create_replacing_zombie!(name: "host:1")

          assert_equal [server.id], RocketJob::Server.where(name: "host:1").collect(&:id)
          refute_equal stuck.id, server.id
        end

        it "raises when a server of the same name is running, without destroying it" do
          live = create_server(name: "host:1", state: :running, heartbeat_at: Time.now)

          error = assert_raises(ArgumentError) { RocketJob::Server.create_replacing_zombie!(name: "host:1") }

          assert_includes error.message, '"host:1"'
          assert_equal [live.id], RocketJob::Server.all.collect(&:id)
        end

        it "raises when a server of the same name is created at the same time" do
          RocketJob::Server.create_indexes
          create_server(name: "host:1", state: :running, heartbeat_at: Time.now)
          # As though the other server were created after this one looked for it.
          none = RocketJob::Server.where(name: "none")

          error = RocketJob::Server.stub(:where, none) do
            assert_raises(ArgumentError) { RocketJob::Server.create_replacing_zombie!(name: "host:1") }
          end

          assert_includes error.message, '"host:1"'
        end

        it "does not requeue the jobs of the server that replaced the zombie after this one read it" do
          RocketJob::Server.create_indexes
          zombie = create_server(name: "host:1", state: :running, heartbeat_at: 5.minutes.ago)
          # Another container with the same host name, whose process is PID 1 too, replaced the zombie first, and a
          # worker of its server started a job.
          other = RocketJob::Server.create_replacing_zombie!(name: "host:1")
          other.started!
          job = RocketJob::Jobs::SimpleJob.create!(state: :running, started_at: Time.now, worker_name: "host:1:1")

          # As though this server read the zombie before the other one destroyed it.
          RocketJob::Server.stub(:where, [zombie]) do
            assert_raises(ArgumentError) { RocketJob::Server.create_replacing_zombie!(name: "host:1") }
          end

          assert_predicate job.reload, :running?
          assert_equal [other.id], RocketJob::Server.all.collect(&:id)
        end
      end

      describe ".destroy_zombies" do
        after do
          RocketJob::Job.delete_all
        end

        it "destroys zombie servers and returns the count" do
          create_server(name: "alive", state: :running, heartbeat_at: Time.now)
          create_server(name: "stale", state: :running, heartbeat_at: 5.minutes.ago)

          assert_equal 1, RocketJob::Server.destroy_zombies
          assert_equal ["alive"], RocketJob::Server.all.collect(&:name)
        end

        it "requeues the jobs of each zombie server that it destroys" do
          create_server(name: "host:1", state: :running, heartbeat_at: 5.minutes.ago)
          job = RocketJob::Jobs::SimpleJob.create!(state: :running, started_at: Time.now, worker_name: "host:1:3")

          assert_equal 1, RocketJob::Server.destroy_zombies
          assert_predicate job.reload, :queued?
        end

        it "does not requeue the jobs of a server that replaced a zombie after it read the zombie" do
          zombie = create_server(name: "host:1", state: :running, heartbeat_at: 5.minutes.ago)
          # The server restarted in the container of the zombie replaced it after housekeeping read every server, and
          # a worker of the new server started a job.
          server = RocketJob::Server.create_replacing_zombie!(name: "host:1")
          server.started!
          job = RocketJob::Jobs::SimpleJob.create!(state: :running, started_at: Time.now, worker_name: "host:1:1")

          count = RocketJob::Server.stub(:each, ->(&block) { [zombie].each(&block) }) do
            RocketJob::Server.destroy_zombies
          end

          assert_equal 0, count
          assert_predicate job.reload, :running?
          assert_equal [server.id], RocketJob::Server.all.collect(&:id)
        end

        it "keeps the name of a zombie server from a new server while it requeues its jobs" do
          zombie  = create_server(name: "host:1", state: :running, heartbeat_at: 5.minutes.ago)
          error   = nil
          requeue = lambda do |_name|
            # A server restarted meanwhile under the same name, such as in the container of the zombie.
            error = assert_raises(ArgumentError) { RocketJob::Server.create_replacing_zombie!(name: "host:1") }
          end

          RocketJob::Job.stub(:requeue_dead_server, requeue) do
            assert zombie.destroy_zombie
          end

          assert_includes error.message, '"host:1"'
          assert_empty RocketJob::Server.all
        end

        it "requeues the jobs of a zombie server later, once its requeue failed" do
          zombie = create_server(name: "host:1", state: :running, heartbeat_at: 5.minutes.ago)
          job    = RocketJob::Jobs::SimpleJob.create!(state: :running, started_at: Time.now, worker_name: "host:1:3")

          RocketJob::Job.stub(:requeue_dead_server, ->(_name) { raise(ArgumentError, "Failover") }) do
            assert_raises(ArgumentError) { zombie.destroy_zombie }
          end

          assert_predicate job.reload, :running?
          assert_equal 0, RocketJob::Server.destroy_zombies, "Not a zombie until it misses its heartbeats again"

          RocketJob::Server.where(_id: zombie.id).update_all("heartbeat.updated_at" => 5.minutes.ago)

          assert_equal 1, RocketJob::Server.destroy_zombies
          assert_predicate job.reload, :queued?
          assert_empty RocketJob::Server.all
        end

        it "keeps a server that refreshed its heartbeat after it was read as a zombie, and its jobs" do
          zombie = create_server(name: "host:1", state: :running, heartbeat_at: 5.minutes.ago)
          job    = RocketJob::Jobs::SimpleJob.create!(state: :running, started_at: Time.now, worker_name: "host:1:1")
          # The server reached the database again, such as after a network partition, once housekeeping read it.
          RocketJob::Server.where(_id: zombie.id).update_all("heartbeat.updated_at" => Time.now)

          count = RocketJob::Server.stub(:each, ->(&block) { [zombie].each(&block) }) do
            RocketJob::Server.destroy_zombies
          end

          assert_equal 0, count
          assert_predicate job.reload, :running?
          assert_equal [zombie.id], RocketJob::Server.all.collect(&:id)
        end

        it "destroys zombie servers also when a job of a class that this process cannot load failed" do
          create_server(name: "stale", state: :running, heartbeat_at: 5.minutes.ago)
          # A job of a class that a release removed, which the failed job retention keeps for days.
          RocketJob::Job.collection.insert_one("_type" => "Server::RemovedJob", "state" => "failed")

          assert_equal 1, RocketJob::Server.destroy_zombies
          assert_empty RocketJob::Server.all
        ensure
          RocketJob::Job.collection.delete_many(_type: "Server::RemovedJob")
        end
      end
    end
  end
end

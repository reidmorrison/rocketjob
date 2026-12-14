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
      end

      describe ".destroy_zombies" do
        it "destroys zombie servers and returns the count" do
          create_server(name: "alive", state: :running, heartbeat_at: Time.now)
          create_server(name: "stale", state: :running, heartbeat_at: 5.minutes.ago)

          assert_equal 1, RocketJob::Server.destroy_zombies
          assert_equal ["alive"], RocketJob::Server.all.collect(&:name)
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

require "yaml"
require "active_support/concern"

module RocketJob
  class Server
    # Model attributes
    module Model
      extend ActiveSupport::Concern

      included do
        store_in collection: "rocket_job.servers"

        # Unique Name of this server instance
        #   Default: `host name:PID`
        # The workers of this server are named after it, see RocketJob::Worker.worker_name, so that the jobs that they
        # were running are requeued when it is destroyed. A server started under the name of a zombie server, see
        # #zombie?, such as one restarted in the same container, replaces it, see .create_replacing_zombie!.
        field :name, type: String, default: -> { Config.server_name }

        # The maximum number of workers this server should start
        #   If set, it will override the default value in RocketJob::Config
        field :max_workers, type: Integer, default: -> { Config.max_workers }

        # When this server process was started
        field :started_at, type: Time

        # The heartbeat information for this server
        embeds_one :heartbeat, class_name: "RocketJob::Heartbeat"

        # Current state
        #   Internal use only. Do not set this field directly
        field :state, type: Mongoid::StringifiedSymbol, default: :starting

        index({name: 1}, background: true, unique: true)

        validates_presence_of :state, :name, :max_workers

        # Requeue any jobs being worked by this server when it is destroyed, see #destroy_zombie for a zombie server.
        before_destroy :requeue_jobs

        # Returns [RocketJob::Server] a new server, as .create! does, after destroying the zombie server of the same
        # name, see #zombie?, if there is one, which requeues its jobs, see #destroy_zombie.
        #
        # A server that is killed, such as by the out of memory killer, leaves its server behind, and one restarted
        # under the same name, such as in a container with the same host name whose process is PID 1 again, or with
        # the same `--name`, could not start while it is there, since the name of each server is unique.
        #
        # Raises [ArgumentError] when a server of the same name is running, since that is another server, such as one
        # in another container with the same host name, which is never destroyed, or is a zombie server that another
        # process is destroying, which keeps its name until it has requeued its jobs, see #destroy_zombie.
        def self.create_replacing_zombie!(attributes = {})
          server = new(attributes)
          in_use = "Another server named #{server.name.inspect} is running, or is a zombie server that another " \
                   "process is destroying. Give each server a unique name, see --name, or, if that server is no longer " \
                   "running, start this one once it has missed its heartbeats for #{zombie_seconds.round} seconds."
          existing = where(name: server.name).first
          if existing
            raise(ArgumentError, in_use) unless existing.zombie?

            existing.destroy_zombie
          end
          server.save!
          server
        rescue Mongo::Error::OperationFailure => e
          # A server of the same name was created since, see the unique index on the name.
          raise(e) unless e.code == 11_000

          raise(ArgumentError, in_use)
        end

        # Destroy's all instances of zombie servers and requeues any jobs still "running"
        # on those servers, see #destroy_zombie.
        # Returns [Integer] the number of zombie servers that it destroyed.
        def self.destroy_zombies
          count = 0
          each do |server|
            next unless server.zombie? && server.destroy_zombie

            count += 1
          end
          count
        end

        # Returns [Float] the number of seconds without a heartbeat after which a server is a zombie, see #zombie?.
        def self.zombie_seconds(missed = 4)
          Config.heartbeat_seconds * missed
        end

        # Scope for all zombie servers
        def self.zombies(missed = 4)
          last_heartbeat_time = Time.now - zombie_seconds(missed)
          any_of(
            {
              :state.in => %i[stopping running paused],
              "$or"     => [
                {"heartbeat.updated_at" => {"$exists" => false}},
                {"heartbeat.updated_at" => {"$lte" => last_heartbeat_time}}
              ]
            },
            # A server that never finished starting, see #zombie?, which compares the whole seconds of the time in its
            # id: an id holds more than its time, so it is compared with the first id of the next second.
            {:state => :starting, :_id.lt => BSON::ObjectId.from_time(Time.at(last_heartbeat_time.to_i + 1))}
          )
        end
      end

      # Returns [true|false] if this server has missed at least the last 4 heartbeats
      #
      # Possible causes for a server to miss its heartbeats:
      # - The server process has died
      # - The server process is "hanging"
      # - The server is no longer able to communicate with the MongoDB Server
      #
      # A server that is still starting has no heartbeat yet: it is a zombie once it was created that long ago, such as
      # one killed, or that lost the database, before it started, which would otherwise keep its name from another
      # server for good, see .create_replacing_zombie!.
      def zombie?(missed = 4)
        return (Time.now - id.generation_time) >= self.class.zombie_seconds(missed) if starting?
        return false unless running? || stopping? || paused?
        return true if heartbeat.nil? || heartbeat.updated_at.nil?

        (Time.now - heartbeat.updated_at) >= self.class.zombie_seconds(missed)
      end

      # Destroys this zombie server, see #zombie?, and requeues its jobs, as #destroy does, but only when this process
      # claims it, and only while it is still a zombie: another process can hold a copy of this server too, such as the
      # housekeeping job of another server, see .destroy_zombies, or another server of the same name that starts at the
      # same time, see .create_replacing_zombie!, and a server that missed its heartbeats can refresh its heartbeat
      # again once this process read it, such as once it reaches the database again, while its workers are still
      # running its jobs. The claim marks the server as stopping, with a heartbeat, so that it is no longer a zombie
      # while this process requeues its jobs. They are requeued by its name, see RocketJob::Job.requeue_dead_server, so
      # its document keeps that name from a new server until they are requeued, and is removed after. When the requeue
      # fails, or this process dies, the server is a zombie again once it has missed its heartbeats, so that another
      # process requeues its jobs later.
      #
      # Returns [true|false] whether it destroyed this server.
      def destroy_zombie
        claimed = self.class.zombies.where(_id: id).
                  find_one_and_update({"$set" => {state: "stopping", "heartbeat.updated_at" => Time.now}})
        return false unless claimed

        logger.warn "Destroying zombie server #{name}, and requeueing its jobs"
        requeue_jobs
        self.class.where(_id: id).delete
        true
      end

      # Updates the heartbeat and returns a refreshed server instance.
      def refresh(worker_count)
        SemanticLogger.silence(:info) do
          find_and_update(
            "heartbeat.updated_at" => Time.now,
            "heartbeat.workers"    => worker_count
          )
        end
      end

      private

      # Requeue any jobs assigned to this server when it is destroyed
      def requeue_jobs
        RocketJob::Job.requeue_dead_server(name)
      end
    end
  end
end

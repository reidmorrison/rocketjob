require "concurrent-ruby"

module RocketJob
  # RocketJob::Event
  #
  # Publish and Subscribe to events. Events are published immediately and usually consumed
  # almost immediately by all subscriber processes.
  class Event
    include SemanticLogger::Loggable
    include Plugins::Document
    include Mongoid::Timestamps

    ALL_EVENTS = "*".freeze

    # MongoDB OperationFailure codes when creating the collection and its TTL index:
    #   The collection exists already, see .create_new_collection.
    NAMESPACE_EXISTS         = 48
    #   An index on the same keys exists with other options, such as another expiry, see .create_ttl_index.
    INDEX_OPTIONS_CONFLICT   = 85
    #   An index of the same name exists on other keys, which is left as it is.
    INDEX_KEY_SPECS_CONFLICT = 86
    #   The index to drop no longer exists, see .drop_index.
    INDEX_NOT_FOUND          = 27

    # Capped collection long polling interval.
    class_attribute :long_poll_seconds, instance_accessor: false
    self.long_poll_seconds = 300

    # Capped collection size.
    # Only used the first time the collection is created.
    #
    # Default: 128MB.
    class_attribute :capped_collection_size, instance_accessor: false
    self.capped_collection_size = 128 * 1024 * 1024

    # Event listener strategy:
    #   :capped  - Tail a capped collection with a tailable cursor (default).
    #              Lowest latency, but requires a data store that supports capped
    #              collections and tailable cursors (i.e. a real MongoDB server).
    #   :polling - Poll a regular collection for new events. Slightly higher latency
    #              (bounded by `poll_interval`), but works on any MongoDB-compatible
    #              store, including AWS DocumentDB which has no capped collections.
    class_attribute :listener_strategy, instance_accessor: false
    self.listener_strategy = :capped

    # Polling strategy: seconds to wait between polls for new events.
    # Also the seconds that the capped strategy waits before it tails the collection again while it holds no event, or
    # after an error, see .tail_capped_collection.
    class_attribute :poll_interval, instance_accessor: false
    self.poll_interval = 1

    # Polling strategy: seconds that each poll looks back for the events that it did not deliver yet, before the time
    # at which the poll before it started, see Poller. An event can reach the collection after events created after it,
    # since each process that publishes one sets its created_at by its own clock, and the insert of one can take longer
    # than that of another. So this is how far the clocks of the processes can differ, plus the longest time that an
    # event can take to reach the collection.
    #
    # Default: 10 seconds.
    class_attribute :poll_look_back_seconds, instance_accessor: false
    self.poll_look_back_seconds = 10

    # Polling strategy: seconds an event is retained before a TTL index removes it.
    # It only needs to exceed the longest time for which a running listener cannot reach the database, such as in a
    # failover: once its polls succeed again, see .poll_collection, it reads the events created in the meantime that
    # are still retained. A server that restarts never reads the events created before it started: its listener starts
    # from the time that its process loaded this class, see .listener.
    #
    # Default: 1 hour.
    class_attribute :event_retention_seconds, instance_accessor: false
    self.event_retention_seconds = 60 * 60

    # Mandatory Event Name
    #   Examples:
    #     '/rocket_job/config'
    #     '/rocket_job/server'
    #     '/rocket_job/worker'
    field :name, type: String

    # Event Action
    #   Examples:
    #     :shutdown
    #     :pause
    #     :updated
    field :action, type: Mongoid::StringifiedSymbol

    # Hash Parameters to be sent with the event (event specific).
    field :parameters, type: Hash

    validates_presence_of :name

    store_in collection: "rocket_job.events"
    # Declares no index on created_at, since the polling strategy creates a TTL index on it, see
    # .create_polling_collection, which an index declared here would conflict with when the indexes of the models are
    # created, such as by `rake db:mongoid:create_indexes`, and the tailable cursor of the capped strategy uses none.

    # Add a subscriber for its events.
    # Returns a handle to the subscription that can be used to unsubscribe
    # this particular subscription
    #
    # Example:
    # class MySubscriber
    #   include RocketJob::Subscriber
    #
    #   def hello
    #     logger.info "Hello Action Received"
    #   end
    #
    #   def show(message:)
    #     logger.info "Received: #{message}"
    #   end
    # end
    #
    # MySubscriber.subscribe
    def self.subscribe(subscriber)
      if block_given?
        begin
          handle = add_subscriber(subscriber)
          yield(subscriber)
        ensure
          unsubscribe(handle) if handle
        end
      else
        add_subscriber(subscriber)
      end
    end

    # Unsubscribes a previous subscription
    def self.unsubscribe(handle)
      @subscribers.each_value { |v| v.delete_if { |i| i.object_id == handle } }
    end

    # Indefinitely watch for new events, dispatching each to its subscribers.
    #   time: the start time from which to start looking for new events.
    def self.listener(time: @load_time)
      Thread.current.name = "rocketjob event"

      case listener_strategy
      when :capped
        create_capped_collection
        logger.info("Event listener started (capped collection)")
        tail_capped_collection(time) { |event| process_event(event) }
      when :polling
        create_polling_collection
        logger.info("Event listener started (polling, interval: #{poll_interval}s)")
        poll_collection(time) { |event| process_event(event) }
      else
        raise(ArgumentError, "Unknown RocketJob::Event.listener_strategy: #{listener_strategy.inspect}")
      end
    rescue Exception => e
      logger.error("#listener Event listener is terminating due to unhandled exception", e)
      raise(e)
    end

    # Create the capped collection only if it does not exist, or convert the collection to a capped one when it is not.
    # Drop the collection before calling this method to re-create it.
    def self.create_capped_collection(size: capped_collection_size)
      create_new_collection(capped: true, size: size) unless collection_exists?
      # Also when another process created the collection, see .create_new_collection, such as by publishing an event.
      convert_to_capped_collection(size) unless collection.capped?
    end

    # Creates the collection with the supplied options, unless another process created it since this one found that it
    # did not exist, such as another server that started at the same time, or one that published an event, whose
    # insert creates a collection that is not capped. MongoDB then raises NamespaceExists, unless it was created with
    # the same options.
    def self.create_new_collection(**options)
      collection.client[collection_name, options].create
    rescue Mongo::Error::OperationFailure => e
      raise(e) unless e.code == NAMESPACE_EXISTS
    end

    @load_time   = Time.now.utc
    @subscribers = Concurrent::Map.new { Concurrent::Array.new }

    def self.add_subscriber(subscriber)
      name               = subscriber.class.event_name
      @subscribers[name] = @subscribers[name] << subscriber
      subscriber.object_id
    end

    # Indefinitely tail the capped collection for new events.
    #   time: the start time from which to start looking for new events.
    #
    # An error of the MongoDB driver, such as when no server is available in a failover, is logged, and the collection
    # is tailed again after poll_interval, from after the last event read, so that an error that recurs, such as on a
    # collection that is not capped, is not tried again at once, over and over.
    def self.tail_capped_collection(time)
      loop do
        with(socket_timeout: long_poll_seconds + 10) do
          filter = {created_at: {"$gt" => time}}
          collection.
            find(filter).
            await_data.
            cursor_type(:tailable_await).
            max_await_time_ms(long_poll_seconds * 1000).
            sort("$natural" => 1).
            each do |doc|
            event = Mongoid::Factory.from_db(Event, doc)
            # Recovery will occur from after the last message read
            time = event.created_at
            yield(event)
          end
        end
        # The cursor ended without an error, as MongoDB ends a tailable cursor at once on a collection that holds no
        # event yet, such as on a new database. So tail the collection again, from after the last event read.
        sleep(poll_interval)
      end
    rescue Mongo::Error, Timeout::Error => e
      logger.info("Creating a new cursor and trying again: #{e.class.name} #{e.message}")
      sleep(poll_interval)
      retry
    end

    # Create the regular (non-capped) collection used by the polling strategy,
    # along with a TTL index that expires old events, see .create_ttl_index.
    #
    # Safe to call repeatedly: it never drops data, and tolerates the collection
    # and index already existing.
    def self.create_polling_collection
      create_new_collection unless collection_exists?
      create_ttl_index
    end

    # Creates the TTL index on created_at, which removes each event event_retention_seconds after it was created, and
    # serves the polls, or gives the index on created_at that expiry when it has another, see .update_ttl_index.
    def self.create_ttl_index
      collection.indexes.create_one({created_at: 1}, expire_after: event_retention_seconds)
    rescue Mongo::Error::OperationFailure => e
      case e.code
      when INDEX_OPTIONS_CONFLICT
        update_ttl_index
      when INDEX_KEY_SPECS_CONFLICT
        nil
      else
        raise(e)
      end
    end

    # Gives the index on created_at, whose options differ, the expiry of event_retention_seconds: with collMod when it
    # is a TTL index, such as one created with another retention, or else by creating it again as one, since collMod
    # makes a TTL index of another index only from MongoDB 5.1. An index on created_at that is not a TTL index is the
    # one that this model declared before v8, which creating the indexes of the models created, such as
    # `rake db:mongoid:create_indexes`.
    def self.update_ttl_index
      index = collection.indexes.find { |spec| spec["key"] == {"created_at" => 1} }
      if index&.key?("expireAfterSeconds")
        collection.database.command(
          collMod: collection_name.to_s,
          index:   {keyPattern: {created_at: 1}, expireAfterSeconds: event_retention_seconds}
        )
      else
        drop_index(index["name"]) if index
        collection.indexes.create_one({created_at: 1}, expire_after: event_retention_seconds)
      end
    end

    # Drops the named index, unless another server dropped it since.
    def self.drop_index(name)
      collection.indexes.drop_one(name)
    rescue Mongo::Error::OperationFailure => e
      raise(e) unless e.code == INDEX_NOT_FOUND
    end

    # Indefinitely poll a regular collection for new events, see Poller.
    #   time: the start time from which to start looking for new events.
    #
    # A poll that fails with an error of the MongoDB driver, such as when no server is available in a failover, is
    # logged and tried again after poll_interval, and the poller keeps the events that it delivered, so that it
    # delivers none of them again.
    def self.poll_collection(time, &block)
      poller = Poller.new(time, poll_look_back_seconds)
      loop do
        begin
          poller.poll(&block)
        rescue Mongo::Error, Timeout::Error => e
          logger.info("Polling failed, retrying: #{e.class.name} #{e.message}")
        end
        sleep(poll_interval)
      end
    end

    # Polls the collection of the polling strategy for new events, see .poll_collection, and delivers each one once.
    #
    # The `_id` of an event cannot tell the events that a poll already read from those that it did not, since the ids
    # that two processes give their events in the same second are not in order. Nor can its `created_at` alone, since
    # each process sets it by its own clock, and an event can reach the collection after events created after it. So
    # each poll reads the events created since the poll before it started, less the look back, see
    # Event.poll_look_back_seconds, and skips those that it delivered already. It never reads the events created
    # before the start time.
    class Poller
      # Parameters
      #   time: [Time]
      #     The start time, after which it delivers the events created.
      #   look_back: [Numeric]
      #     The seconds that each poll looks back, before the time at which the poll before it started.
      def initialize(time, look_back)
        @time      = time
        @look_back = look_back
        @since     = time
        # The created_at of each event that it delivered, by its id, while a poll can read it again.
        @delivered = {}
      end

      # Yields each event that it did not deliver yet, in the order in which they were created.
      #
      # A poll that fails, or whose block raises, leaves it as it was before the poll, besides the events that it
      # delivered.
      def poll
        started = Time.now
        from    = [@time, @since - @look_back].max
        @delivered.delete_if { |_id, created_at| created_at <= from }
        Event.collection.find(created_at: {"$gt" => from}).sort(created_at: 1, _id: 1).each do |doc|
          next if @delivered.key?(doc["_id"])

          @delivered[doc["_id"]] = doc["created_at"]
          yield(Mongoid::Factory.from_db(Event, doc))
        end
        @since = started
      end
    end

    # Process a new event, calling registered subscribers.
    def self.process_event(event)
      logger.info("Event Received", event.attributes)

      if @subscribers.key?(event.name)
        @subscribers[event.name].each { |subscriber| subscriber.process_action(event.action, event.parameters) }
      end

      if @subscribers.key?(ALL_EVENTS)
        @subscribers[ALL_EVENTS].each { |subscriber| subscriber.process_event(event.name, event.action, event.parameters) }
      end
    rescue StandardError => e
      logger.error("Unknown subscriber. Continuing..", e)
    end

    def self.collection_exists?
      collection.database.collection_names.include?(collection_name.to_s)
    end

    # Convert a non-capped collection to capped
    def self.convert_to_capped_collection(size)
      collection.database.command("convertToCapped" => collection_name.to_s, "size" => size)
    end
  end
end

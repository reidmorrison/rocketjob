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
    # Also the seconds that the capped strategy waits before it tails the collection again while it holds no event,
    # see .tail_capped_collection.
    class_attribute :poll_interval, instance_accessor: false
    self.poll_interval = 1

    # Polling strategy: seconds an event is retained before a TTL index removes it.
    # Must comfortably exceed the longest expected listener downtime so that a
    # restarting server can still recover events published while it was away.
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
    # def MySubscriber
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
    rescue Mongo::Error::SocketError, Mongo::Error::SocketTimeoutError, Mongo::Error::OperationFailure, Timeout::Error => e
      logger.info("Creating a new cursor and trying again: #{e.class.name} #{e.message}")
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

    # Indefinitely poll a regular collection for new events.
    #   time: the start time from which to start looking for new events.
    #
    # After the first poll the `_id` of the last event seen is used as the
    # watermark, which is monotonic and unique, so events sharing a `created_at`
    # timestamp are never skipped.
    def self.poll_collection(time, &block)
      last_id = nil
      loop do
        last_id = poll_once(time, last_id, &block)
        sleep(poll_interval)
      end
    rescue Mongo::Error::SocketError, Mongo::Error::SocketTimeoutError, Mongo::Error::OperationFailure, Timeout::Error => e
      logger.info("Polling failed, retrying: #{e.class.name} #{e.message}")
      sleep(poll_interval)
      retry
    end

    # Perform a single polling pass, yielding every event newer than the watermark
    # and returning the new watermark (the `_id` of the last event seen, or the
    # supplied `last_id` when no new events were found).
    def self.poll_once(time, last_id = nil)
      filter = last_id ? {_id: {"$gt" => last_id}} : {created_at: {"$gt" => time}}
      collection.find(filter).sort(_id: 1).each do |doc|
        last_id = doc["_id"]
        yield(Mongoid::Factory.from_db(Event, doc))
      end
      last_id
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

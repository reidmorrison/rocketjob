require_relative "test_helper"

# Subscriber that records the actions dispatched to it for a single named event.
class EventTestRecorder
  include RocketJob::Subscriber

  self.event_name = "EventTestRecorder"

  attr_reader :received

  def hello(message: nil)
    @received = [:hello, message]
  end

  def boom
    raise "boom"
  end
end

# Subscriber that listens to every published event.
class EventTestAllEvents
  include RocketJob::Subscriber

  self.event_name = RocketJob::Event::ALL_EVENTS

  attr_reader :events

  def initialize
    @events = []
  end

  def process_event(name, action, parameters)
    @events << [name, action, parameters]
  end
end

class EventTest < Minitest::Test
  describe RocketJob::Event do
    before do
      reset_subscribers
    end

    after do
      reset_subscribers
    end

    # The subscriber registry is class level state shared across the process,
    # so reset it between tests to keep them isolated.
    def reset_subscribers
      empty = Concurrent::Map.new { Concurrent::Array.new }
      RocketJob::Event.instance_variable_set(:@subscribers, empty)
    end

    describe "validations" do
      it "requires a name" do
        event = RocketJob::Event.new

        refute_predicate event, :valid?
        assert_predicate event.errors[:name], :present?
      end

      it "is valid with a name" do
        assert_predicate RocketJob::Event.new(name: "/rocket_job/server"), :valid?
      end
    end

    describe ".subscribe" do
      it "registers a subscriber and returns its object id as a handle" do
        subscriber = EventTestRecorder.new
        handle     = RocketJob::Event.subscribe(subscriber)

        assert_equal subscriber.object_id, handle
      end

      it "yields the subscriber and unsubscribes when the block completes" do
        subscriber = EventTestRecorder.new
        yielded    = nil

        RocketJob::Event.subscribe(subscriber) do |s|
          yielded = s
          registered = RocketJob::Event.instance_variable_get(:@subscribers)["EventTestRecorder"]

          assert_includes registered, subscriber
        end

        assert_equal subscriber, yielded
        registered = RocketJob::Event.instance_variable_get(:@subscribers)["EventTestRecorder"]

        refute_includes registered, subscriber
      end

      it "unsubscribes even when the block raises" do
        subscriber = EventTestRecorder.new
        assert_raises(RuntimeError) do
          RocketJob::Event.subscribe(subscriber) { raise "kaboom" }
        end
        registered = RocketJob::Event.instance_variable_get(:@subscribers)["EventTestRecorder"]

        refute_includes registered, subscriber
      end
    end

    describe ".unsubscribe" do
      it "removes only the subscriber matching the handle" do
        keep   = EventTestRecorder.new
        remove = EventTestRecorder.new
        RocketJob::Event.subscribe(keep)
        handle = RocketJob::Event.subscribe(remove)

        RocketJob::Event.unsubscribe(handle)

        registered = RocketJob::Event.instance_variable_get(:@subscribers)["EventTestRecorder"]

        assert_includes registered, keep
        refute_includes registered, remove
      end
    end

    describe ".process_event" do
      it "dispatches the action to a subscriber registered for the event name" do
        subscriber = EventTestRecorder.new
        RocketJob::Event.subscribe(subscriber)

        event = RocketJob::Event.new(name: "EventTestRecorder", action: :hello, parameters: {"message" => "hi"})
        RocketJob::Event.process_event(event)

        assert_equal [:hello, "hi"], subscriber.received
      end

      it "notifies all-events subscribers via process_event" do
        listener = EventTestAllEvents.new
        RocketJob::Event.subscribe(listener)

        event = RocketJob::Event.new(name: "EventTestRecorder", action: :hello, parameters: {"message" => "hi"})
        RocketJob::Event.process_event(event)

        assert_equal [["EventTestRecorder", :hello, {"message" => "hi"}]], listener.events
      end

      it "does nothing when there are no subscribers for the event name" do
        event = RocketJob::Event.new(name: "Nobody", action: :hello)
        # Should not raise.
        assert_nil RocketJob::Event.process_event(event)
      end

      it "rescues exceptions raised by a subscriber" do
        subscriber = EventTestRecorder.new
        RocketJob::Event.subscribe(subscriber)

        event = RocketJob::Event.new(name: "EventTestRecorder", action: :boom)
        # process_action swallows the error, so process_event completes cleanly.
        RocketJob::Event.process_event(event)
      end
    end

    describe "capped collection" do
      before do
        RocketJob::Event.collection.drop
      end

      after do
        RocketJob::Event.collection.drop
      end

      describe ".collection_exists?" do
        it "is false before the collection is created" do
          refute_predicate RocketJob::Event, :collection_exists?
        end

        it "is true once the collection is created" do
          RocketJob::Event.create_capped_collection

          assert_predicate RocketJob::Event, :collection_exists?
        end
      end

      describe ".create_capped_collection" do
        it "creates a capped collection when none exists" do
          RocketJob::Event.create_capped_collection

          assert_predicate RocketJob::Event.collection, :capped?
        end

        it "converts an existing non-capped collection to capped" do
          # Create a plain, non-capped collection first.
          RocketJob::Event.create!(name: "/rocket_job/server", action: :seed)

          refute_predicate RocketJob::Event.collection, :capped?

          RocketJob::Event.create_capped_collection

          assert_predicate RocketJob::Event.collection, :capped?
        end

        # MongoDB raises NamespaceExists for a collection created at the same time with other options.
        it "goes on when another server creates the collection at the same time" do
          RocketJob::Event.create_capped_collection(size: 1024 * 1024)
          # As though another server, of another size, created it after this one found that it did not exist.
          RocketJob::Event.stub(:collection_exists?, false) do
            RocketJob::Event.create_capped_collection
          end

          assert_predicate RocketJob::Event.collection, :capped?
        end

        it "converts the collection to capped when a published event creates it at the same time" do
          # Inserting an event creates a collection that is not capped.
          RocketJob::Event.create!(name: "/rocket_job/server", action: :seed)
          RocketJob::Event.stub(:collection_exists?, false) do
            RocketJob::Event.create_capped_collection
          end

          assert_predicate RocketJob::Event.collection, :capped?
        end
      end

      describe ".tail_capped_collection" do
        it "goes on listening on a collection that holds no event yet, as on a new database" do
          RocketJob::Event.create_capped_collection
          received = Queue.new
          RocketJob::Event.stub(:poll_interval, 0.01) do
            listener = Thread.new do
              RocketJob::Event.tail_capped_collection(Time.now.utc - 1) { |event| received << event }
            end

            refute listener.join(0.2), "Expected the listener to go on listening"

            RocketJob::Event.create!(name: "EventTestRecorder", action: :hello)

            assert_equal "EventTestRecorder", received.pop(timeout: 5)&.name
          ensure
            listener&.kill
            listener&.join
          end
        end

        it "goes on listening, after poll_interval, once it can reach the database again, such as after a failover" do
          RocketJob::Event.create_capped_collection
          received    = Queue.new
          calls       = Queue.new
          database    = RocketJob::Event.method(:collection)
          failures    = 2
          unreachable = lambda do
            calls << :collection
            if failures.positive?
              failures -= 1
              # As in a failover that outlasts the server selection timeout.
              raise(Mongo::Error::NoServerAvailable.new(Mongo::ServerSelector.primary, nil, "No server is available"))
            end
            database.call
          end
          pause = lambda do |seconds|
            calls << :sleep
            Kernel.sleep(seconds)
          end
          RocketJob::Event.stub(:poll_interval, 0.01) do
            RocketJob::Event.stub(:sleep, pause) do
              RocketJob::Event.stub(:collection, unreachable) do
                listener = Thread.new do
                  RocketJob::Event.tail_capped_collection(Time.now.utc - 1) { |event| received << event }
                end

                assert_equal %i[collection sleep collection sleep collection], Array.new(5) { calls.pop(timeout: 5) }

                RocketJob::Event.create!(name: "EventTestRecorder", action: :hello)

                assert_equal "EventTestRecorder", received.pop(timeout: 5)&.name
              ensure
                listener&.kill
                listener&.join
              end
            end
          end
        end
      end
    end

    describe "polling collection" do
      before do
        RocketJob::Event.collection.drop
      end

      after do
        RocketJob::Event.collection.drop
      end

      describe ".create_polling_collection" do
        it "creates a regular, non-capped collection" do
          RocketJob::Event.create_polling_collection

          assert_predicate RocketJob::Event, :collection_exists?
          refute_predicate RocketJob::Event.collection, :capped?
        end

        it "creates a TTL index on created_at" do
          RocketJob::Event.create_polling_collection

          ttl_index = RocketJob::Event.collection.indexes.find { |i| i["key"] == {"created_at" => 1} }

          refute_nil ttl_index, "expected a created_at index"
          assert_equal RocketJob::Event.event_retention_seconds, ttl_index["expireAfterSeconds"]
        end

        it "is idempotent when called repeatedly" do
          RocketJob::Event.create_polling_collection
          # Should not raise on the second call.
          RocketJob::Event.create_polling_collection

          assert_predicate RocketJob::Event, :collection_exists?
        end

        it "changes the retention of an existing TTL index to event_retention_seconds" do
          RocketJob::Event.create_polling_collection
          RocketJob::Event.stub(:event_retention_seconds, 120) do
            RocketJob::Event.create_polling_collection
          end

          assert_equal 120, created_at_index["expireAfterSeconds"]
        end

        it "makes a TTL index of an index on created_at without one, as Rocket Job's index declaration created" do
          RocketJob::Event.collection.indexes.create_one({created_at: 1}, background: true)

          RocketJob::Event.create_polling_collection

          assert_equal RocketJob::Event.event_retention_seconds, created_at_index["expireAfterSeconds"]
        end

        it "keeps the TTL index when the indexes of the models are created, before or after it" do
          RocketJob::Event.create_indexes
          RocketJob::Event.create_polling_collection
          RocketJob::Event.create_indexes

          assert_equal RocketJob::Event.event_retention_seconds, created_at_index["expireAfterSeconds"]
        end

        def created_at_index
          RocketJob::Event.collection.indexes.find { |index| index["key"] == {"created_at" => 1} }
        end
      end

      describe ".poll_collection" do
        before do
          RocketJob::Event.create_polling_collection
        end

        # Runs .poll_collection on a thread of its own, from the supplied start time, giving each event to the supplied
        # subscriber, and yields a lambda that returns once a poll that started after it was called has ended.
        def poll_collection(start, subscriber)
          polls = Queue.new
          after_poll = lambda do |_seconds|
            polls << true
            Kernel.sleep(0.001)
          end
          RocketJob::Event.stub(:sleep, after_poll) do
            thread = Thread.new { RocketJob::Event.poll_collection(start, &subscriber) }
            polled = lambda do
              polls.clear
              2.times { polls.pop(timeout: 5) }
            end
            yield(polled)
          ensure
            thread&.kill
            thread&.join
          end
        end

        it "delivers an event of another process whose id sorts before that of an event that it delivered" do
          received = Queue.new
          poll_collection(Time.now.utc - 1, ->(event) { received << event.id }) do |polled|
            later = RocketJob::Event.create!(name: "EventTestRecorder", action: :hello)
            polled.call
            # The ids that two processes give their events in the same second are not in the order of their creation.
            earlier = RocketJob::Event.create!(
              _id:        BSON::ObjectId.from_time(later.created_at - 1),
              name:       "EventTestRecorder",
              action:     :hello,
              created_at: later.created_at
            )
            polled.call

            assert_equal [later.id, earlier.id], Array.new(received.size) { received.pop }
          end
        end

        it "does not deliver an event again after a poll fails" do
          received   = Queue.new
          subscriber = lambda do |event|
            received << event.id
            # As though the connection failed while the poll read the events, such as in a failover.
            raise(Mongo::Error::SocketError, "connection reset") if received.size == 1
          end
          poll_collection(Time.now.utc - 1, subscriber) do |polled|
            event = RocketJob::Event.create!(name: "EventTestRecorder", action: :hello)
            polled.call
            polled.call

            assert_equal [event.id], Array.new(received.size) { received.pop }
          end
        end

        it "goes on polling once it can reach the database again, such as after a failover" do
          received    = Queue.new
          database    = RocketJob::Event.method(:collection)
          failures    = 2
          unreachable = lambda do
            if failures.positive?
              failures -= 1
              # As in a failover that outlasts the server selection timeout.
              raise(Mongo::Error::NoServerAvailable.new(Mongo::ServerSelector.primary, nil, "No server is available"))
            end
            database.call
          end
          event = RocketJob::Event.create!(name: "EventTestRecorder", action: :hello)
          RocketJob::Event.stub(:collection, unreachable) do
            poll_collection(Time.now.utc - 1, ->(polled_event) { received << polled_event.id }) do |polled|
              polled.call
              polled.call

              assert_equal [event.id], Array.new(received.size) { received.pop }
            end
          end
        end
      end

      describe RocketJob::Event::Poller do
        before do
          RocketJob::Event.create_polling_collection
        end

        let(:start) { Time.now.utc - 1 }
        let(:poller) { RocketJob::Event::Poller.new(start, 10) }

        # Returns [Array<BSON::ObjectId>] the ids of the events that a poll of the poller yields.
        def poll
          seen = []
          poller.poll { |event| seen << event.id }
          seen
        end

        def create_event(**attributes)
          RocketJob::Event.create!(name: "EventTestRecorder", action: :hello, **attributes)
        end

        it "yields events newer than the start time" do
          event = create_event

          assert_equal [event.id], poll
        end

        it "ignores events at or before the start time" do
          create_event(created_at: start)
          create_event(created_at: start - 1)

          assert_empty poll
        end

        it "yields each event once, over several polls" do
          first = create_event

          assert_equal [first.id], poll

          second = create_event

          assert_equal [second.id], poll
          assert_empty poll
        end

        it "does not skip events sharing a created_at timestamp" do
          stamp = Time.now.utc
          two   = Array.new(2) { create_event(created_at: stamp) }

          assert_equal two.map(&:id).sort, poll.sort
        end

        it "yields an event sharing the created_at of one that the poll before it yielded" do
          first = create_event

          assert_equal [first.id], poll

          # Another process, whose ids sort before those of this one in the same second.
          other = create_event(_id: BSON::ObjectId.from_time(first.created_at - 1), created_at: first.created_at)

          assert_equal [other.id], poll
        end

        describe "of a listener that started a minute ago" do
          let(:start) { Time.now.utc - 60 }

          it "yields an event that reaches the collection after a poll that started after it was created" do
            assert_empty poll

            # Created by a process whose clock is behind, or whose insert took longer.
            late = create_event(created_at: Time.now.utc - 5)

            assert_equal [late.id], poll
          end

          it "does not yield an event created before the look back of the poll before it" do
            assert_empty poll

            create_event(created_at: Time.now.utc - 11)

            assert_empty poll
          end
        end

        it "yields again none of the events that a poll yielded before it failed" do
          first  = create_event
          second = create_event
          seen   = []

          assert_raises(Mongo::Error::SocketError) do
            poller.poll do |event|
              seen << event.id
              raise(Mongo::Error::SocketError, "connection reset")
            end
          end

          assert_equal [first.id], seen
          assert_equal [second.id], poll
        end
      end
    end
  end
end

require_relative "../test_helper"

module Sliced
  class InputTest < Minitest::Test
    describe RocketJob::Sliced::Input do
      let(:collection_name) { :"rocket_job.slices.test" }

      let :input do
        RocketJob::Sliced::Input.new(
          collection_name: collection_name,
          slice_size:      2
        )
      end

      let(:slice) { input.new(records: %w[hello world]) }
      let(:worker_name) { "ThisIsMe" }
      let(:lines) { %w[Line1 Line2 Line3] }
      let(:data) { lines.join("\n") + "\n" }

      before do
        input.delete_all
      end

      after do
        input.drop
      end

      describe "initialize" do
        it "create index" do
          input.upload { |io| io << "hello" }

          assert input.collection.indexes.any? { |i| i["name"] == "state_1__id_1" }, "must have state and _id index"
        end
      end

      describe "#create_indexes" do
        it "creates the indexes once, until the collection is dropped, rather than for each slice that is uploaded" do
          input.upload_slice(%w[hello])
          input.collection.indexes.drop_one("state_1__id_1")
          input.upload_slice(%w[world])

          refute input.collection.indexes.any? { |i| i["name"] == "state_1__id_1" }, "must not look for the index again"

          input.drop
          input.upload_slice(%w[again])

          assert input.collection.indexes.any? { |i| i["name"] == "state_1__id_1" }, "must create it again once dropped"
        end
      end

      describe "#upload with a block" do
        it "slice size 1" do
          input.slice_size = 1
          count            = input.upload { |records| lines.each { |line| records << line } }

          assert_equal 3, count
          assert_equal 3, input.count
          assert_equal 1, input.first.first_record_number
          assert_equal 3, input.last.first_record_number
          result = input.collect(&:to_a).join("\n") + "\n"

          assert_equal data, result
        end

        it "slice size 2" do
          input.slice_size = 2
          count            = input.upload { |records| lines.each { |line| records << line } }

          assert_equal 3, count
          assert_equal 2, input.count
          assert_equal 1, input.first.first_record_number
          assert_equal 3, input.last.first_record_number
          result = input.collect(&:to_a).join("\n") + "\n"

          assert_equal data, result
        end

        it "slice size 3" do
          input.slice_size = 3
          count            = input.upload { |records| lines.each { |line| records << line } }

          assert_equal 3, count
          assert_equal 1, input.count
          assert_equal 1, input.first.first_record_number
          result = input.collect(&:to_a).join("\n") + "\n"

          assert_equal data, result
        end

        it "upload records according to slice_size" do
          count = input.upload do |records|
            (1..10).each { |i| records << i }
          end

          assert_equal 10, count
          assert_equal 5, input.count
          assert_equal [1, 2], input.first.to_a
          assert_equal [9, 10], input.last.to_a
        end

        it "upload no records" do
          count = input.upload do |_records|
            nil
          end

          assert_equal 0, count
          assert_equal 0, input.count
        end

        it "upload odd records according to slice_size" do
          count = input.upload do |records|
            (1..11).each { |i| records << i }
          end

          assert_equal 11, count
          assert_equal 6, input.count
          assert_equal [1, 2], input.first.to_a
          assert_equal [11], input.last.to_a
        end

        it "keeps the slices of earlier uploads when the indexes cannot be created" do
          input.upload { |records| records << "first" }

          input.stub(:create_indexes, -> { raise(Mongo::Error::SocketError, "connection lost") }) do
            assert_raises(Mongo::Error::SocketError) { input.upload { |records| records << "second" } }
          end

          assert_equal [%w[first]], input.collect(&:to_a)
        end

        it "keeps the slices of earlier uploads when they cannot be counted" do
          input.upload { |records| records << "first" }

          input.stub(:count, -> { raise(Mongo::Error::SocketError, "connection lost") }) do
            assert_raises(Mongo::Error::SocketError) { input.upload { |records| records << "second" } }
          end

          assert_equal [%w[first]], input.collect(&:to_a)
        end

        it "stores the records that a block wrote before it broke out" do
          input.upload do |records|
            records << "first"
            break
          end

          assert_equal [%w[first]], input.collect(&:to_a)
        end

        it "stores none of the records that a block wrote before it raised" do
          inserted = []

          input.stub(:insert_many, ->(slices) { inserted.concat(slices) }) do
            assert_raises(ArgumentError) do
              input.upload do |records|
                records << "first"
                raise(ArgumentError, "bad")
              end
            end
          end

          assert_empty inserted
        end

        it "raises the error of a block, rather than that of storing the records that it wrote before it" do
          error = assert_raises(ArgumentError) do
            input.upload do |records|
              records << "caf\xE9".b
              raise(ArgumentError, "bad")
            end
          end

          assert_equal "bad", error.message
        end

        it "raises the error of a batch of slices that cannot be inserted, rather than insert it again" do
          insert_many = input.method(:insert_many)
          calls       = 0
          inserting   = lambda do |slices|
            calls += 1
            raise(Mongo::Error::SocketError, "connection lost") if calls == 1

            insert_many.call(slices)
          end

          input.stub(:insert_many, inserting) do
            assert_raises(Mongo::Error::SocketError) do
              input.upload(slice_batch_size: 2) { |records| (1..10).each { |i| records << i } }
            end
          end

          assert_equal 1, calls
        end
      end

      describe "#upload to IOStreams" do
        it "is a store of slices of the slice size of the input, which IOStreams writes the lines of a file to" do
          count = input.upload do |writer|
            assert_kind_of IOStreams::Slice::Target, writer
            assert_equal 2, writer.slice_size
            IOStreams.stream(writer).writer(:line) { |io| io << "name" << "Jack" << "Jill" << "Bob" }
          end

          assert_equal 3, count
          assert_equal [%w[Jack Jill], %w[Bob]], input.collect(&:to_a)
          assert_equal([%w[name], %w[name]], input.collect { |slice| slice.records.header })
        end
      end

      describe "#range_slice" do
        it "holds one range, as an upload of a range stores each one" do
          input.upload_integer_range(1, 1)
          stored = input.first.records
          sample = input.range_slice

          assert_equal [[1, 1]], sample.rows
          assert_equal [stored.header, stored.format, stored.blank_rows?], [sample.header, sample.format, sample.blank_rows?]
        end
      end

      describe "#upload_integer_range" do
        before do
          input.slice_size = 10
        end

        it "handle single value" do
          count = input.upload_integer_range(1, 1)

          assert_equal 1, count, input.first.inspect
          assert_equal [[[1, 1]]], input.collect(&:to_a)
        end

        it "handle single range" do
          count = input.upload_integer_range(1, 10)

          assert_equal 1, count, input.first.inspect
          assert_equal [[[1, 10]]], input.collect(&:to_a)
        end

        it "handle longer range" do
          count = input.upload_integer_range(1, 11)

          assert_equal 2, count, input.collect(&:to_a).inspect
          assert_equal [[[1, 10]], [[11, 11]]], input.collect(&:to_a)
        end

        it "handle even longer range" do
          count = input.upload_integer_range(0, 44)

          assert_equal 5, count, input.collect(&:to_a).inspect
          assert_equal [[[0, 9]], [[10, 19]], [[20, 29]], [[30, 39]], [[40, 44]]], input.collect(&:to_a)
        end

        it "raises for a slice size below 1, rather than upload ranges without end" do
          [0, -1].each do |slice_size|
            input.slice_size = slice_size
            # Times out, rather than hang, should the ranges have no end.
            error = assert_raises(ArgumentError) { Timeout.timeout(5) { input.upload_integer_range(1, 10) } }

            assert_includes error.message, "slice_size #{slice_size}"
          end

          assert_equal 0, input.count
        end
      end

      describe "#upload_integer_range_in_reverse_order" do
        before do
          input.slice_size = 10
        end

        it "handle single value" do
          count = input.upload_integer_range_in_reverse_order(1, 1)

          assert_equal 1, count, input.first.inspect
          assert_equal [[[1, 1]]], input.collect(&:to_a)
          assert_equal [1], input.collect(&:first_record_number)
        end

        it "handle single range" do
          count = input.upload_integer_range_in_reverse_order(1, 10)

          assert_equal 1, count, input.first.inspect
          assert_equal [[[1, 10]]], input.collect(&:to_a)
          assert_equal [1], input.collect(&:first_record_number)
        end

        it "handle longer range" do
          count = input.upload_integer_range_in_reverse_order(1, 11)

          assert_equal 2, count, input.collect(&:to_a).inspect
          assert_equal [[[2, 11]], [[1, 1]]], input.collect(&:to_a)
          assert_equal [1, 2], input.collect(&:first_record_number)
        end

        it "handle even longer range" do
          count = input.upload_integer_range_in_reverse_order(0, 44)

          assert_equal 5, count, input.collect(&:to_a).inspect
          assert_equal [[[35, 44]], [[25, 34]], [[15, 24]], [[5, 14]], [[0, 4]]], input.collect(&:to_a)
          assert_equal [1, 2, 3, 4, 5], input.collect(&:first_record_number)
        end

        it "handle partial range" do
          count = input.upload_integer_range_in_reverse_order(5, 44)

          assert_equal 4, count, input.collect(&:to_a).inspect
          assert_equal [[[35, 44]], [[25, 34]], [[15, 24]], [[5, 14]]], input.collect(&:to_a)
          assert_equal [1, 2, 3, 4], input.collect(&:first_record_number)
        end

        it "raises for a slice size below 1, rather than upload ranges without end" do
          [0, -1].each do |slice_size|
            input.slice_size = slice_size
            # Times out, rather than hang, should the ranges have no end.
            error = assert_raises(ArgumentError) { Timeout.timeout(5) { input.upload_integer_range_in_reverse_order(1, 10) } }

            assert_includes error.message, "slice_size #{slice_size}"
          end

          assert_equal 0, input.count
        end
      end

      describe "#count" do
        it "count slices" do
          first = input.new(records: %w[hello world])
          input << first

          assert_equal 1, input.count

          second = input.new(records: %w[more records and more])
          input << second

          assert_equal 2, input.count

          third = input.new(records: %w[this is the last])
          input << third

          assert_equal 3, input.count

          assert_equal 3, input.queued.count
          assert_equal 0, input.running.count
          assert_equal 0, input.failed.count

          assert slice = input.next_slice(worker_name)
          assert_equal first.id, slice.id
          assert_predicate slice, :running?
          assert_equal 2, input.queued.count
          assert_equal 1, input.running.count
          assert_equal 0, input.failed.count

          assert slice = input.next_slice(worker_name)
          assert_equal second.id, slice.id
          assert_predicate slice, :running?
          assert_equal 1, input.queued.count
          assert_equal 2, input.running.count
          assert_equal 0, input.failed.count

          slice.fail!

          failed_slice = slice

          assert_equal 1, input.queued.count
          assert_equal 1, input.running.count
          assert_equal 1, input.failed.count

          assert slice = input.next_slice(worker_name)
          assert_equal third.id, slice.id
          assert_predicate slice, :running?
          assert_equal 0, input.queued.count
          assert_equal 2, input.running.count
          assert_equal 1, input.failed.count

          assert_nil input.next_slice(worker_name)
          assert_equal 0, input.queued.count
          assert_equal 2, input.running.count
          assert_equal 1, input.failed.count

          failed_slice.retry!

          assert_predicate failed_slice, :queued?
          assert_equal 1, input.queued.count
          assert_equal 2, input.running.count
          assert_equal 0, input.failed.count

          assert slice = input.next_slice(worker_name)
          assert_equal second.id, slice.id
          assert_predicate slice, :running?
          assert_equal 0, input.queued.count
          assert_equal 3, input.running.count
          assert_equal 0, input.failed.count
        end
      end

      describe "#each_failed_record" do
        it "return the correct failed record" do
          first = input.new(records: %w[hello world])
          first.start
          input << first

          assert_equal 1, input.count

          second = input.new(records: %w[more records and more])
          second.start
          input << second
          second.processing_at_record = 2

          assert_equal 2, input.count

          third = input.new(records: %w[this is the last])
          third.start
          input << third

          assert_equal 3, input.count

          exception = nil
          begin
            RocketJob.blah
          rescue StandardError => e
            exception = e
          end

          second.fail!(exception)
          second.save!
          count = 0
          input.each_failed_record do |record, slice|
            count += 1

            assert_equal "records", record
            assert_equal second.id, slice.id
            assert_equal second.to_a, slice.to_a
          end
          assert_equal 1, count, "No failed records returned"
        end
      end

      describe "#requeue_failed" do
        it "requeue failed slices" do
          first = input.new(records: %w[hello world])
          input << first

          assert_equal 1, input.count

          second = input.new(records: %w[more records and more])
          input << second
          second.processing_at_record = 2

          assert_equal 2, input.count

          third = input.new(records: %w[this is the last])
          input << third

          assert_equal 3, input.count

          exception = nil
          begin
            RocketJob.blah
          rescue StandardError => e
            exception = e
          end

          second.start
          second.fail!(exception)

          assert_equal 2, input.queued.count
          assert_equal 0, input.running.count
          assert_equal 1, input.failed.count

          assert_equal 1, input.requeue_failed.modified_count

          assert_equal 3, input.queued.count
          assert_equal 0, input.running.count
          assert_equal 0, input.failed.count
        end
      end

      describe "#requeue_running" do
        it "requeue running slices" do
          first = input.new(records: %w[hello world], worker_name: worker_name)
          first.start
          input << first

          assert_equal 1, input.count

          second = input.new(records: %w[more records and more], worker_name: worker_name)
          input << second

          assert_equal 2, input.count

          third = input.new(records: %w[this is the last], worker_name: "other")
          third.start
          input << third

          assert_equal 3, input.count

          assert_equal 1, input.queued.count
          assert_equal 2, input.running.count
          assert_equal 0, input.failed.count

          assert_equal 1, input.requeue_running(worker_name).modified_count

          assert_equal 2, input.queued.count
          assert_equal 1, input.running.count
          assert_equal 0, input.failed.count
        end

        it "requeues only the slices of the workers on the server" do
          mine = input.new(records: %w[hello], worker_name: "host:12:1")
          mine.start
          input << mine

          other = input.new(records: %w[world], worker_name: "host:123:1")
          other.start
          input << other

          assert_equal 1, input.requeue_running("host:12").modified_count
          assert_equal ["host:123:1"], input.running.collect(&:worker_name)
        end

        it "requeues every running slice when no server is named" do
          %w[host:12:1 host:123:1].each do |worker_name|
            slice = input.new(records: %w[hello], worker_name: worker_name)
            slice.start
            input << slice
          end

          assert_equal 2, input.requeue_running(nil).modified_count
          assert_equal 0, input.running.count
        end
      end

      describe "#give_back" do
        it "gives back a slice that its worker still holds, as it was before the claim" do
          input << input.new(records: %w[hello])
          slice = input.next_slice(worker_name)

          assert_equal 1, input.give_back(slice).modified_count
          assert_equal 1, input.queued.count
          assert_nil input.first.worker_name
          assert_nil input.first.started_at
        end

        it "does not give back a slice that another worker claimed since" do
          input << input.new(records: %w[hello])
          slice = input.next_slice(worker_name)
          input.requeue_running(nil)
          input.next_slice("other")

          assert_equal 0, input.give_back(slice).modified_count
          assert_equal ["other"], input.running.collect(&:worker_name)
        end
      end

      describe "#next_slice" do
        it "return the next available slice" do
          assert_nil input.next_slice(worker_name)

          first  = input.create!(records: %w[hello world])
          second = input.create!(records: %w[more records and more])
          third  = input.new(records: %w[this is the last])
          third.start!

          assert_equal 3, input.count

          assert slice = input.next_slice(worker_name)
          assert_equal collection_name, slice.collection_name
          assert_equal first.id, slice.id
          assert_predicate slice, :running?
          assert_equal worker_name, slice.worker_name
          slice = input.find(slice.id)

          assert_predicate slice, :running?
          assert_equal worker_name, slice.worker_name

          assert slice = input.next_slice(worker_name)
          assert_equal collection_name, slice.collection_name
          assert_equal second.id, slice.id
          assert_predicate slice, :running?
          assert_equal worker_name, slice.worker_name
          slice = input.find(slice.id)

          assert_predicate slice, :running?
          assert_equal worker_name, slice.worker_name

          assert_nil input.next_slice(worker_name)
          assert_equal 3, input.count
        end
      end
    end
  end
end

require_relative "../test_helper"

module Sliced
  class SliceTest < Minitest::Test
    describe RocketJob::Sliced::Slice do
      let :slices do
        RocketJob::Sliced::Slice.with_collection(:slice_test_specific)
      end

      let :collection_name do
        :slice_test_specific
      end

      let :slice do
        RocketJob::Sliced::Slice.new(collection_name: collection_name)
      end

      let :dataset do
        ["hello", "world", 1, 3.25, Time.at(Time.now.to_i), [1, 2], {"a" => 43}, true, false, :symbol, nil]
      end

      let :exception do
        RocketJob.blah
      rescue StandardError => e
        e
      end

      before do
        slices.delete_all
      end

      describe "#size" do
        it "return the records size" do
          slice << "hello"

          assert_equal 1, slice.size
        end
      end

      describe "#<<" do
        it "add records" do
          assert_equal 0, slice.size
          slice << "hello"

          assert_equal 1, slice.size
          slice << "next"

          assert_equal 2, slice.size
          assert_equal "hello", slice.first
        end
      end

      describe "#to_a" do
        it "return the array of records" do
          slice << "hello"
          slice << "world"

          assert_equal 2, slice.size
          arr = slice.to_a

          assert_equal %w[hello world], arr, -> { arr.ai }
        end
      end

      describe "#records" do
        it "return the array of records" do
          slice << "hello"
          slice << "world"

          assert_equal 2, slice.size
          arr = slice.records

          assert_equal %w[hello world], arr.to_a, -> { arr.ai }
        end

        it "set the array of records" do
          slice << "hello"
          slice << "world"

          assert_equal 2, slice.size
          slice.records = %w[hello world]

          assert_equal 2, slice.size
          arr = slice.records

          assert_equal %w[hello world], arr, -> { arr.ai }
        end
      end

      describe "#unprocessed_records" do
        it "answers the records from the one that was being processed on" do
          slice.records                  = %w[a b c d]
          slice.processing_record_number = 3

          assert_equal %w[c d], slice.unprocessed_records
        end

        it "answers none past the last record, and none for a slice without records" do
          slice.records                  = %w[a b]
          slice.processing_record_number = 3

          assert_empty slice.unprocessed_records
          slice.records = []

          assert_empty slice.unprocessed_records
        end

        it "answers every record before a worker processed one" do
          slice.records = %w[a b]

          assert_equal %w[a b], slice.unprocessed_records
          slice.processing_record_number = 0

          assert_equal %w[a b], slice.unprocessed_records
        end

        it "raises for fewer records than come before the one that was being processed" do
          slice.records                  = %w[c]
          slice.processing_record_number = 3

          error = assert_raises(ArgumentError) { slice.unprocessed_records }
          assert_match(/\ASlice holds 1 record, fewer than come before record 3 that was being processed/, error.message)
        end
      end

      describe "#find" do
        it "returned document has the same collection" do
          slice << "1"
          slice << "2"
          slice.save!

          assert found_slice = slices.find(slice.id)
          assert_equal collection_name, found_slice.collection_name
        end
      end

      describe "#first" do
        it "returned document has the same collection" do
          slice << "1"
          slice << "2"
          slice.save!

          assert found_slice = slices.first
          assert_equal collection_name, found_slice.collection_name
        end
      end

      describe "#fail" do
        it "without exception" do
          slice.start
          slice.worker_name = "me"

          assert_nil slice.failure_count
          slice.fail

          assert_equal 1, slice.failure_count
          assert_nil slice.exception
        end

        it "with exception" do
          slice.start
          slice.worker_name = "me"
          slice.fail!(exception)

          assert_equal 1, slice.failure_count
          assert slice.exception
          assert_equal exception.class.name, slice.exception.class_name
          assert_equal exception.message, slice.exception.message
          assert_equal exception.backtrace, slice.exception.backtrace
          assert_equal "me", slice.exception.worker_name
          assert_equal collection_name, slice.collection_name
        end
      end

      describe "#save" do
        it "persists" do
          slice << "1"
          slice << "2"

          assert slice.save!
          assert_equal collection_name, slice.collection_name
          assert found_slice = slices.find(slice.id)
          assert_equal slice.state, found_slice.state
          assert_equal slice.to_a, found_slice.to_a
          assert_equal collection_name, found_slice.collection_name
        end

        it "test_it" do
          slice << "1"
          slice << "2"

          assert slice.save!
          assert found_slice = slices.find(slice.id)
          assert_equal slice.state, found_slice.state
          assert_equal slice.to_a, found_slice.to_a
          assert_equal collection_name, found_slice.collection_name
        end

        it "works for state machine" do
          slice << "1"
          slice << "2"

          assert slice.start!
          assert found_slice = slices.find(slice.id)
          assert_equal slice.state, found_slice.state
          assert_equal slice.to_a, found_slice.to_a
          assert_equal collection_name, found_slice.collection_name
        end

        it "updates existing record" do
          slice << "1"
          slice << "2"

          assert slice.start!
          assert slice.complete!
          assert found_slice = slices.find(slice.id)
          assert_equal slice.state, found_slice.state
          assert_equal slice.to_a, found_slice.to_a
          assert_equal collection_name, found_slice.collection_name
        end
      end

      it "transition states" do
        assert_equal :queued, slice.state
        slice.start

        assert_equal :running, slice.state
        slice.fail

        assert_equal :failed, slice.state
        slice.retry

        assert_equal :queued, slice.state
        slice.start

        assert_equal :running, slice.state
        slice.complete

        assert_equal :completed, slice.state
      end
    end
  end
end

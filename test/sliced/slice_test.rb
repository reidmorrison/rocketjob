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

      describe "#fail_on_exception!" do
        it "fails the slice with the exception" do
          slice.start
          slice.worker_name = "me"
          slice.fail_on_exception! { raise(ArgumentError, "first") }

          assert_predicate slice, :failed?
          assert_equal "first", slice.exception.message
          assert_equal "me", slice.exception.worker_name
        end

        it "records the exception of a slice that has already failed" do
          slice.start
          slice.fail(RuntimeError.new("first"))
          slice.worker_name = "me"
          slice.fail_on_exception! { raise(ArgumentError, "second") }

          assert_equal "ArgumentError", slice.exception.class_name
          assert_equal "second", slice.exception.message
          assert_equal "me", slice.exception.worker_name
        end

        it "re-raises the exception when asked" do
          slice.start
          assert_raises(ArgumentError) { slice.fail_on_exception!(true) { raise(ArgumentError, "first") } }
        end

        it "saves the failure and the record that it points at, without the records that the block changed in place" do
          slice.records = %w[hello world]
          slice.save!
          found = slices.find(slice.id)
          found.start!
          found.fail_on_exception! do
            found.processing_at_record = 2
            found.first << " changed"
            raise(ArgumentError, "bad")
          end
          saved = slices.find(slice.id)

          assert_predicate saved, :failed?
          assert_equal ["bad", 1, 2], [saved.exception.message, saved.failure_count, saved.processing_at_record]
          assert_equal %w[hello world], saved.to_a
        end

        it "saves the failure when the block changed a record so that it can no longer be saved" do
          slice.records = %w[José]
          slice.save!
          found = slices.find(slice.id)
          found.start!
          found.fail_on_exception! do
            found.first.force_encoding(Encoding::BINARY)
            raise(ArgumentError, "bad")
          end
          saved = slices.find(slice.id)

          assert_predicate saved, :failed?
          assert_equal "bad", saved.exception.message
          assert_equal %w[José], saved.to_a
        end

        it "records the exception of a slice that has already failed, without the records that the block changed" do
          slice.records = %w[hello]
          slice.save!
          found = slices.find(slice.id)
          found.start!
          found.fail!(RuntimeError.new("first"))
          found.fail_on_exception! do
            found.first << " changed"
            raise(ArgumentError, "second")
          end
          saved = slices.find(slice.id)

          assert_equal "second", saved.exception.message
          assert_equal %w[hello], saved.to_a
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

      describe "#replace_record" do
        it "replaces the record at the index, and saves it with the slice" do
          slice.records = %w[same same other]
          slice.replace_record(1, "changed")
          slice.save!

          assert_equal %w[same changed other], slices.find(slice.id).records
        end

        it "raises for an index without a record" do
          slice.records = %w[only]

          assert_raises(IndexError) { slice.replace_record(1, "changed") }
          assert_equal %w[only], slice.records
        end
      end

      describe "#records_from" do
        it "returns the records from the record number on" do
          slice.records = %w[a b c]

          assert_equal %w[b c], slice.records_from(2)
          assert_equal %w[a b c], slice.records_from(1)
          assert_empty slice.records_from(4)
        end

        it "numbers records that are not the rows of a file by their place, from the first record number" do
          slice.first_record_number = 51
          slice.records             = %w[a b c]

          assert_equal %w[b c], slice.records_from(52)
          assert_equal %w[a b c], slice.records_from(1)
          assert_empty slice.records_from(54)
        end
      end

      describe "#each_unprocessed_record" do
        let(:category) { RocketJob::Category::Input.new }

        # Returns each record that the slice yields with its numbers, and the record that it points at as it does.
        def unprocessed(slice)
          yielded = []
          slice.each_unprocessed_record(category) do |record, line_number, record_number|
            yielded << [record, line_number, record_number, slice.processing_at_record]
          end
          yielded
        end

        it "yields each record from the first, numbered from the first record number, and then points after the last" do
          slice.first_record_number = 51
          slice.records             = %w[a b c]

          refute_predicate slice, :partly_processed?
          assert_equal [["a", nil, 51, 51], ["b", nil, 52, 52], ["c", nil, 53, 53]], unprocessed(slice)
          assert_equal 54, slice.processing_at_record
        end

        it "yields an Array record as a whole, numbered by the slice rather than by its values" do
          slice.first_record_number = 51
          slice.records             = [["a", 1, 99], ["b", 2, 98]]

          assert_equal [[["a", 1, 99], nil, 51, 51], [["b", 2, 98], nil, 52, 52]], unprocessed(slice)
          assert_equal 53, slice.processing_at_record
        end

        it "resumes at the record being processed" do
          slice.first_record_number  = 51
          slice.records              = %w[a b c]
          slice.processing_at_record = 52

          assert_predicate slice, :partly_processed?
          assert_equal [["b", nil, 52, 52], ["c", nil, 53, 53]], unprocessed(slice)
        end

        it "yields each record again from the first once it is rewound" do
          slice.first_record_number  = 51
          slice.records              = %w[a b c]
          slice.processing_at_record = 52
          slice.rewind

          refute_predicate slice, :partly_processed?
          assert_equal [["a", nil, 51, 51], ["b", nil, 52, 52], ["c", nil, 53, 53]], unprocessed(slice)
        end

        it "yields each record again from the first once an attempt that held its changes did not commit them" do
          slice.records = %w[a b c]
          slice.hold_changes
          slice.processing_at_record = 2

          assert_predicate slice, :uncommitted?

          slice.hold_changes

          assert_equal [["a", nil, 1, 1], ["b", nil, 2, 2], ["c", nil, 3, 3]], unprocessed(slice)
        end

        it "runs a block once the changes of its attempt are committed" do
          slice.records = %w[a b c]
          ran           = []
          slice.once_committed { ran << :at_once }

          assert_equal [:at_once], ran

          slice.hold_changes
          slice.once_committed { ran << :held }

          assert_equal [:at_once], ran

          slice.commit_changes

          assert_equal %i[at_once held], ran

          slice.once_committed { ran << :after_commit }

          assert_equal %i[at_once held after_commit], ran
        end

        it "never runs a block that waited for the commit of an attempt that did not commit" do
          slice.records = %w[a b c]
          ran           = []
          slice.hold_changes
          slice.once_committed { ran << :held }
          slice.hold_changes
          slice.commit_changes

          assert_empty ran
        end

        it "holds no changes for an attempt without a record left to process, whose failure leaves it after its last" do
          slice.records              = %w[a b c]
          slice.processing_at_record = 4
          slice.hold_changes

          refute_predicate slice, :uncommitted?

          ran = []
          slice.once_committed { ran << :at_once }

          assert_equal [:at_once], ran

          slice.hold_changes

          assert_empty unprocessed(slice)
        end

        it "yields no record once it skipped those it did not process, also in an attempt that held changes" do
          slice.first_record_number = 51
          slice.records             = %w[a b c]
          slice.hold_changes
          slice.processing_at_record = 52
          slice.skip_unprocessed_records

          assert_equal 54, slice.processing_at_record
          refute_predicate slice, :uncommitted?, "Ends the attempt that held changes"

          slice.exception = RocketJob::JobException.new(message: "Failed after the slice")

          assert_nil slice.failed_record, "Has no failed record, as once every record is processed"

          slice.hold_changes

          assert_empty unprocessed(slice)
        end

        it "resumes after the records that an attempt processed once it committed their changes" do
          slice.records = %w[a b c]
          slice.hold_changes
          slice.processing_at_record = 2
          slice.commit_changes

          refute_predicate slice, :uncommitted?

          slice.hold_changes

          assert_equal [["b", nil, 2, 2], ["c", nil, 3, 3]], unprocessed(slice)
        end

        it "stays on a record removed before it, as it is numbered by its place" do
          slice.records              = %w[a b c]
          slice.processing_at_record = 2
          slice.delete_record(0)

          assert_equal 1, slice.processing_at_record
          assert_equal [["b", nil, 1, 1], ["c", nil, 2, 2]], unprocessed(slice)
        end

        it "yields nothing once the record being processed and those after it are removed" do
          slice.records              = IOStreams::Slice.new(%w[a b c], header: %w[name], format: :csv, record_number: 1)
          slice.processing_at_record = 3
          slice.delete_record(2)
          slice.delete_record(0)

          assert_nil slice.current_record_number
          assert_empty unprocessed(slice)
          assert_equal 3, slice.processing_at_record
        end

        it "points at the record in the same place when the rows are assigned in an Array" do
          slice.records = IOStreams::Slice.new(%w[a b c d], header: %w[name], format: :csv, record_number: 1)
          slice.delete_record(0)
          slice.processing_at_record = 3
          slice.records              = slice.map(&:upcase)

          assert_equal 2, slice.processing_record_number
          assert_equal [["C", nil, 2, 2], ["D", nil, 3, 3]], unprocessed(slice)
        end

        it "stays on a row assigned in an Array, which keeps its number, when a row before it is removed" do
          slice.records              = IOStreams::Slice.new(%w[a b c d], header: %w[name], format: :csv, record_number: 1)
          slice.records              = slice.map(&:upcase)
          slice.processing_at_record = 3
          slice.delete_record(0)

          assert_equal [["C", nil, 3, 3], ["D", nil, 4, 4]], unprocessed(slice)
        end

        it "numbers each row of chained appends to the rows of a file" do
          slice.records = IOStreams::Slice.new(%w[a], header: %w[name], format: :csv, record_number: 11)
          slice << "b" << "c"
          slice.processing_at_record = 13

          assert_equal [["c", nil, 13, 13]], unprocessed(slice)
        end

        it "numbers a row added to the rows of a file as the record after the last" do
          slice.first_record_number = 51
          slice << "a"
          slice.records = IOStreams::Slice.new(%w[a b], header: %w[name], format: :csv, record_number: 51)
          slice << "c"
          slice.processing_at_record = 53

          assert_equal [["c", nil, 53, 53]], unprocessed(slice)
        end

        it "points at the record in the same place when rows are replaced by Hashes" do
          slice.records = IOStreams::Slice.new(%w[a b c d], header: %w[name], format: :csv, record_number: 1)
          slice.delete_record(0)
          slice.processing_at_record = 3
          slice.records              = slice.map { |name| {"name" => name} }

          assert_equal [[{"name" => "c"}, nil, 2, 2], [{"name" => "d"}, nil, 3, 3]], unprocessed(slice)
        end

        it "is still partly processed once a processed record is removed, so that its output is added to" do
          slice.records              = %w[a b c]
          slice.processing_at_record = 2
          slice.delete_record(0)

          assert_equal 1, slice.processing_at_record
          assert_predicate slice, :partly_processed?
        end

        it "points at the record that the block raises for" do
          slice.records = %w[a b]
          error         = assert_raises(RuntimeError) do
            slice.each_unprocessed_record(category) { |record| raise("bad") if record == "b" }
          end

          assert_equal "bad", error.message
          assert_equal 2, slice.processing_at_record
        end
      end

      describe "#record_number_at" do
        it "numbers records that are not the rows of a file by their place, from the first record number" do
          slice.first_record_number = 51
          slice.records             = %w[a b c]

          assert_equal [51, 53], [slice.record_number_at(0), slice.record_number_at(2)]
          assert_nil slice.line_number_at(0)
        end

        it "numbers the record being processed, also in an empty slice" do
          slice.first_record_number = 51

          assert_equal 51, slice.current_record_number
          assert_nil slice.current_line_number
          slice.records = %w[a b c]
          slice.processing_at_record = 53

          assert_equal 53, slice.current_record_number
        end
      end

      describe "#delete_record" do
        it "removes only the record at the index, and saves it with the slice" do
          slice.records = %w[same same other]

          assert_equal "same", slice.delete_record(1)
          slice.save!

          assert_equal %w[same other], slices.find(slice.id).records
        end

        it "raises for an index without a record" do
          slice.records = %w[only]

          assert_raises(IndexError) { slice.delete_record(1) }
          assert_equal %w[only], slice.records
        end
      end

      describe "a failure after records were removed" do
        let(:category) { RocketJob::Category::Input.new }

        # Saves a slice of the supplied records, and finds it, as a worker claims it. Removes records from it with the
        # supplied block, as a before_slice callback does, and processes the rest, raising for the record named by
        # `raise_at`, or once every record is processed, as an after_slice callback can, which fails the slice.
        #
        # Returns the slice as its retry reads it.
        def fail_after_removing(records, raise_at: nil)
          slice.records = records
          slice.save!
          found = slices.find(slice.id)
          found.start!
          found.fail_on_exception! do
            yield(found)
            found.each_unprocessed_record(category) { |record| raise(ArgumentError, record) if record == raise_at }
            raise(ArgumentError, "after_slice")
          end
          slices.find(slice.id)
        end

        # Returns the records that the retry of the supplied slice processes once the supplied block removed the same
        # records from it again, as its before_slice callback does.
        def processed_on_retry(retried)
          yield(retried)
          processed = []
          retried.each_unprocessed_record(category) { |record| processed << record }
          processed
        end

        it "saves the record that failed by its number in the records as stored, after one before it was removed by place" do
          remove = ->(found) { found.delete_record(0) }
          stored = fail_after_removing(%w[a b c d], raise_at: "c", &remove)

          assert_equal %w[a b c d], stored.to_a
          assert_equal [3, "c"], [stored.processing_at_record, stored.failed_record]
          assert_equal %w[c d], processed_on_retry(stored, &remove)
        end

        it "saves the record that failed by its number in the records as stored, after one before it was removed by content" do
          remove = ->(found) { found.delete_record(found.find_index("b")) }
          stored = fail_after_removing(%w[a b c d e], raise_at: "d", &remove)

          assert_equal [4, "d"], [stored.processing_at_record, stored.failed_record]
          assert_equal %w[d e], processed_on_retry(stored, &remove)
        end

        it "saves the record that failed by its number in the records as stored, after several were removed in any order" do
          remove = lambda do |found|
            found.delete_record(3)
            found.delete_record(0)
            found.delete_record(1)
          end
          stored = fail_after_removing(%w[a b c d e f], raise_at: "f", &remove)

          assert_equal [6, "f"], [stored.processing_at_record, stored.failed_record]
          assert_equal %w[f], processed_on_retry(stored, &remove)
        end

        it "saves the record that failed by its number in the records as stored, after one was removed by a negative index" do
          remove = ->(found) { found.delete_record(-3) }
          stored = fail_after_removing(%w[a b c d], raise_at: "d", &remove)

          assert_equal [4, "d"], [stored.processing_at_record, stored.failed_record]
          assert_equal %w[d], processed_on_retry(stored, &remove)
        end

        it "saves the record that failed by its number, which a record removed after it does not change" do
          remove = ->(found) { found.delete_record(3) }
          stored = fail_after_removing(%w[a b c d], raise_at: "b", &remove)

          assert_equal [2, "b"], [stored.processing_at_record, stored.failed_record]
          assert_equal %w[b c], processed_on_retry(stored, &remove)
        end

        it "saves that it points after the last record once every record is processed, also after one was removed" do
          remove = ->(found) { found.delete_record(0) }
          stored = fail_after_removing(%w[a b c d], &remove)

          assert_equal 5, stored.processing_at_record
          assert_nil stored.failed_record
          assert_nil stored.current_record_number
          assert_empty processed_on_retry(stored, &remove)
        end

        it "saves a record appended after one was removed as the record after the last as stored, and resumes at it" do
          change = lambda do |found|
            found.delete_record(0)
            found << "trailer"
          end
          stored = fail_after_removing(%w[header a b c], raise_at: "trailer", &change)

          assert_equal %w[header a b c], stored.to_a
          assert_equal 5, stored.processing_at_record
          assert_equal %w[trailer], processed_on_retry(stored, &change)
        end

        it "resumes at the first of the records appended after one was removed, which failed" do
          change = lambda do |found|
            found.delete_record(0)
            %w[x y z].each { |record| found << record }
          end
          stored = fail_after_removing(%w[header a b c], raise_at: "x", &change)

          assert_equal %w[x y z], processed_on_retry(stored, &change)
        end

        it "resumes at a row appended to the rows of a file, once a row was removed and the rest assigned in an Array" do
          change = lambda do |found|
            found.delete_record(0)
            found.records = found.map(&:upcase)
            found << "X"
          end
          stored = fail_after_removing(IOStreams::Slice.new(%w[header a b c], format: :text, record_number: 1),
                                       raise_at: "X", &change)

          assert_equal 5, stored.processing_at_record
          assert_equal %w[X], processed_on_retry(stored, &change)
        end

        it "resumes at a record split from a row of a file, once the rows after it were removed and the rest assigned" do
          change = lambda do |found|
            while (index = found.find_index { |row| row.start_with?("TRAILER") })
              found.delete_record(index)
            end
            found.records = found.flat_map { |row| row.split("|") }
          end
          stored = fail_after_removing(IOStreams::Slice.new(%w[x|y TRAILER1 TRAILER2], format: :text, record_number: 1),
                                       raise_at: "y", &change)

          assert_equal %w[y], processed_on_retry(stored, &change)
        end

        it "resumes at a row appended to the rows of a file, once the rows after the first were removed" do
          change = lambda do |found|
            found.delete_record(1)
            found.delete_record(1)
            found << "X"
          end
          stored = fail_after_removing(IOStreams::Slice.new(%w[a t1 t2], format: :text, record_number: 1),
                                       raise_at: "X", &change)

          assert_equal %w[X], processed_on_retry(stored, &change)
        end

        it "resumes at a row appended to the rows of a file, once a row was removed and another dropped in an Array" do
          change = lambda do |found|
            found.delete_record(0)
            found.records = found.reject { |row| row.start_with?("TRAILER") }
            found << "SUMMARY"
          end
          stored = fail_after_removing(IOStreams::Slice.new(%w[HEADER a TRAILER b], format: :text, record_number: 1),
                                       raise_at: "SUMMARY", &change)

          assert_equal %w[SUMMARY], processed_on_retry(stored, &change)
        end

        it "resumes at a Hash appended in an Array, once a row was removed, another dropped and the rest turned into Hashes" do
          change = lambda do |found|
            found.delete_record(0)
            found.records = found.reject { |row| row.start_with?("TRAILER") }
            found.records = found.map { |row| {"name" => row} }
            found.records = found.to_a + [{"name" => "SUMMARY"}]
          end
          stored = fail_after_removing(IOStreams::Slice.new(%w[HEADER a TRAILER b], format: :text, record_number: 1),
                                       raise_at: {"name" => "SUMMARY"}, &change)

          assert_equal([{"name" => "SUMMARY"}], processed_on_retry(stored, &change))
        end

        it "resumes at a row appended to the rows of a file stored without a row, once another was dropped in an Array" do
          rows = IOStreams::Slice.new([], format: :text)
          {"a" => 1, "b" => 3, "TRAILER" => 4}.each_pair { |row, number| rows.add(row, record_number: number) }
          change = lambda do |found|
            found.records = found.reject { |row| row.start_with?("TRAILER") }
            found << "SUMMARY"
          end
          stored = fail_after_removing(rows, raise_at: "SUMMARY", &change)

          assert_equal %w[SUMMARY], processed_on_retry(stored, &change)
        end

        it "resumes at a row appended in a second Array, once a first dropped a row of rows stored without a row" do
          rows = IOStreams::Slice.new([], format: :text)
          {"a" => 1, "b" => 2, "c" => 4}.each_pair { |row, number| rows.add(row, record_number: number) }
          change = lambda do |found|
            found.records = found.reject { |row| row == "b" }
            found.records = found.to_a + ["SUMMARY"]
          end
          stored = fail_after_removing(rows, raise_at: "SUMMARY", &change)

          assert_equal %w[SUMMARY], processed_on_retry(stored, &change)
        end

        it "resumes at a record split in a second Array, once a first dropped a row of rows stored without a row" do
          rows = IOStreams::Slice.new([], format: :text)
          {"a" => 1, "b" => 2, "c" => 4}.each_pair { |row, number| rows.add(row, record_number: number) }
          change = lambda do |found|
            found.records = found.reject { |row| row == "b" }
            found.records = found.flat_map { |row| row == "c" ? %w[c1 c2] : [row] }
          end
          stored = fail_after_removing(rows, raise_at: "c2", &change)

          assert_equal %w[c2], processed_on_retry(stored, &change)
        end

        it "resumes at a record in a second Array, once an empty one replaced rows stored without a row" do
          rows = IOStreams::Slice.new([], format: :text)
          {"a" => 1, "b" => 2, "c" => 4}.each_pair { |row, number| rows.add(row, record_number: number) }
          change = lambda do |found|
            found.records = []
            found.records = %w[S T U]
          end
          stored = fail_after_removing(rows, raise_at: "U", &change)

          assert_equal %w[U], processed_on_retry(stored, &change)
        end

        it "resumes at a record appended in an Array to rows of a file, once a removal lay after the last of a shorter Array" do
          change = lambda do |found|
            found.delete_record(1)
            found.records = found.to_a.take(1)
            # Only an Array that replaces the rows of a file notes the removed places again, see Slice#note_replaced_rows.
            found.records = IOStreams::Slice.new(found.to_a, format: :text, record_number: found.first_record_number)
            found.records = found.to_a + %w[X Y]
          end
          stored = fail_after_removing(%w[a b c d e], raise_at: "X", &change)

          assert_equal %w[X Y], processed_on_retry(stored, &change)
        end

        it "resumes at the second of two records added in an Array, without processing the first again" do
          change = ->(found) { found.records = found.to_a + %w[T1 T2] }
          stored = fail_after_removing(%w[a b c], raise_at: "T2", &change)

          assert_equal %w[T2], processed_on_retry(stored, &change)
        end

        it "saves the record that failed by the number that it keeps in the rows of a file" do
          remove = ->(found) { found.delete_record(0) }
          stored = fail_after_removing(IOStreams::Slice.new(%w[a b c d], format: :text, record_number: 1), raise_at: "c",
                                       &remove)

          assert_equal [3, "c"], [stored.processing_at_record, stored.failed_record]
          assert_equal %w[c d], processed_on_retry(stored, &remove)
        end

        it "saves the record that failed by the number that it keeps in the rows of a file, once they were assigned in an Array" do
          remove = lambda do |found|
            found.delete_record(0)
            found.records = found.map(&:upcase)
          end
          stored = fail_after_removing(IOStreams::Slice.new(%w[a b c d e], format: :text, record_number: 1), raise_at: "D",
                                       &remove)

          assert_equal %w[a b c d e], stored.to_a
          assert_equal [4, "d"], [stored.processing_at_record, stored.failed_record]
          assert_equal %w[D E], processed_on_retry(stored, &remove)
        end

        it "saves the record that failed by the number that it keeps in the rows of a file, once they were replaced by Hashes" do
          remove = lambda do |found|
            found.delete_record(0)
            found.records = found.map { |row| {"name" => row} }
          end
          stored = fail_after_removing(IOStreams::Slice.new(%w[a b c d e], format: :text, record_number: 1),
                                       raise_at: {"name" => "d"}, &remove)

          assert_equal [4, "d"], [stored.processing_at_record, stored.failed_record]
          assert_equal([{"name" => "d"}, {"name" => "e"}], processed_on_retry(stored, &remove))
        end

        it "saves the record that failed by the number that it keeps in the rows of a file, also after a row stored before" do
          rows = IOStreams::Slice.new([], format: :text)
          {"a" => 1, "c" => 3, "d" => 4, "e" => 5}.each_pair { |row, number| rows.add(row, record_number: number) }
          remove = lambda do |found|
            found.delete_record(0)
            found.records = found.map(&:upcase)
          end
          stored = fail_after_removing(rows, raise_at: "D", &remove)

          assert_equal [4, "d"], [stored.processing_at_record, stored.failed_record]
          assert_equal %w[D E], processed_on_retry(stored, &remove)
        end

        it "saves the record that failed by its number in the records as stored, after records were assigned in place" do
          remove = lambda do |found|
            found.delete_record(0)
            found.records = found.map(&:upcase)
          end
          stored = fail_after_removing(%w[a b c d e], raise_at: "D", &remove)

          assert_equal [4, "d"], [stored.processing_at_record, stored.failed_record]
          assert_equal %w[D E], processed_on_retry(stored, &remove)
        end

        it "saves the record that failed by its number in the records as they are now, once the slice saved them" do
          stored = fail_after_removing(%w[a b c d], raise_at: "c") do |found|
            found.delete_record(0)
            found.save!
          end

          assert_equal %w[b c d], stored.to_a
          assert_equal [2, "c"], [stored.processing_at_record, stored.failed_record]
        end

        it "saves the record that failed by its number in the records as they are now, once the slice read them again" do
          stored = fail_after_removing(%w[a b c d], raise_at: "c") do |found|
            found.delete_record(0)
            found.reload
          end

          assert_equal [3, "c"], [stored.processing_at_record, stored.failed_record]
        end

        it "saves no record to resume at when it fails before it processed one" do
          stored = fail_after_removing(%w[a b c d]) do |found|
            found.delete_record(0)
            raise(ArgumentError, "before_slice")
          end

          assert_nil stored.processing_at_record
          assert_equal %w[a b c d], stored.to_a
        end

        it "still points at the record that failed in the records as they are now, also once it fails again" do
          slice.records = %w[a b c d]
          slice.save!
          found = slices.find(slice.id)
          found.start!
          found.fail_on_exception! do
            found.delete_record(0)
            found.each_unprocessed_record(category) { |record| raise(ArgumentError, record) if record == "c" }
          end

          assert_equal [2, "c", 2], [found.processing_at_record, found.failed_record, found.current_record_number]

          found.fail_on_exception! { raise(ArgumentError, "again") }
          stored = slices.find(slice.id)

          assert_equal 2, found.processing_at_record
          assert_equal [3, "c", "again"], [stored.processing_at_record, stored.failed_record, stored.exception.message]
        end
      end

      describe "the rows of a file" do
        let(:rows) do
          IOStreams::Slice.new(["Jack,21", "", "Jill,22"], header: %w[Name AGE], format: :csv, line_number: 2,
                                                           record_number: 1)
        end

        # The line and record number of each row of the supplied slice of rows.
        def numbers_of(rows)
          rows.each.map { |_row, line_number, record_number| [line_number, record_number] }
        end

        it "keep their header row when a record is replaced or removed" do
          slice.records = rows
          slice.replace_record(0, "Jack,22")
          slice.delete_record(1)
          slice.save!
          found = slices.find(slice.id)

          assert_equal ["Jack,22", "Jill,22"], found.records.rows
          assert_equal %w[Name AGE], found.records.header
        end

        it "keep the line and record number of each row when a record is replaced or removed" do
          slice.records = rows
          slice.replace_record(-1, "Jill,23")

          assert_equal "", slice.delete_record(1)
          slice.save!
          found = slices.find(slice.id)

          assert_equal ["Jack,21", "Jill,23"], found.records.rows
          assert_equal [[2, 1], [4, 3]], numbers_of(found.records)
        end

        it "raise for an index without a record, rather than change the rows" do
          slice.records = rows

          assert_raises(IndexError) { slice.replace_record(3, "Joe,23") }
          assert_raises(IndexError) { slice.delete_record(-4) }
          assert_equal rows, slice.records
        end

        it "keep the numbers of the rows after a quoted value with line breaks when saved" do
          rows = IOStreams::Slice.new([], header: %w[Name NOTE], format: :csv)
          rows.add("Jack,one", line_number: 2, record_number: 1)
          rows.add("Jill,\"line one\nline two\"", line_number: 3, record_number: 2)
          rows.add("Joe,three", line_number: 5, record_number: 3)
          slice.records = rows
          slice.save!

          assert_equal [[2, 1], [3, 2], [5, 3]], numbers_of(slices.find(slice.id).records)
        end

        it "are read as an Array of rows by the slice" do
          slice.records = rows

          assert_equal rows.rows, slice.to_a
          assert_equal "Jill,22", slice.at(2)
          assert_equal ["Jack,21"], slice.first(1)
          assert_equal [["Jack,21", 0], ["", 1], ["Jill,22", 2]], slice.each_with_index.to_a
        end

        it "answer their own record and line numbers, which they keep when a record is removed" do
          slice.first_record_number = 51
          slice.records             = rows
          slice.delete_record(0)

          assert_equal [2, 3], [slice.record_number_at(0), slice.record_number_at(1)]
          assert_equal [3, 4], [slice.line_number_at(0), slice.line_number_at(1)]
          slice.processing_at_record = 3

          assert_equal 3, slice.current_record_number
          assert_equal 4, slice.current_line_number
        end

        it "are numbered from the first record number, without lines, when assigned in an Array" do
          slice.first_record_number = 51
          slice.records             = rows
          slice.records             = slice.map(&:upcase)

          assert_equal 52, slice.record_number_at(1)
          assert_nil slice.line_number_at(1)
        end

        it "raise when a row has no record number, rather than guess it" do
          error = assert_raises(ArgumentError) do
            slice.records = IOStreams::Slice.new(["Jack,21"], header: %w[Name AGE], format: :csv)
          end

          assert_includes error.message, "record number"
          assert_empty slice.records
        end

        it "name the record that failed" do
          slice.records = rows
          slice.processing_at_record = 3
          slice.fail(RuntimeError.new("bad"))

          assert_equal "Jill,22", slice.failed_record
        end

        it "keeps the header row and format that they carry" do
          slice.records = rows
          slice.save!
          found = slices.find(slice.id)

          assert_kind_of IOStreams::Slice, found.records
          assert_equal rows.rows, found.records.rows
          assert_equal %w[Name AGE], found.records.header
          assert_equal :csv, found.records.format
        end

        it "keep their header row and format when a changed copy of them is assigned back" do
          slice.records = rows
          slice.save!
          found         = slices.find(slice.id)
          records       = found.to_a.dup
          records[2]    = "Jill,23"
          found.records = records
          found.save!
          saved = slices.find(slice.id).records

          assert_kind_of IOStreams::Slice, saved
          assert_equal ["Jack,21", "", "Jill,23"], saved.rows
          assert_equal %w[Name AGE], saved.header
          assert_equal :csv, saved.format
        end

        it "keep how they are read when a changed copy of typed rows is assigned back, such as rows not to cast again" do
          schema        = {"fields" => [{"name" => "name"}, {"name" => "age", "type" => "integer"}]}
          slice.records = IOStreams::Slice.new([["Jack", 21], [nil, nil]], header: %w[name age], format: :array,
                                                                            schema: schema, blank_rows: false,
                                                                            record_number: 1)
          slice.save!
          found         = slices.find(slice.id)
          records       = found.to_a.dup
          records[0]    = ["Jack", 22]
          found.records = records
          found.save!
          saved = slices.find(slice.id).records

          assert_equal [["Jack", 22], [nil, nil]], saved.rows
          assert_equal [%w[name age], :array, true, false], [saved.header, saved.format, saved.typed?, saved.blank_rows?]
        end

        it "are replaced as they are by records that are not rows" do
          slice.records = rows
          slice.records = [{"name" => "Jack"}]

          assert_equal [{"name" => "Jack"}], slice.records
          assert_instance_of Array, slice.records
        end

        it "from a record number start at the first row that the slice still holds at or after it" do
          slice.records              = rows
          slice.processing_at_record = 1
          slice.delete_record(0)

          assert_equal ["", "Jill,22"], slice.records_from(1).rows
          assert_equal 2, slice.current_record_number
          assert_equal 1, slice.processing_record_number
          slice.delete_record(0)

          assert_equal ["Jill,22"], slice.records_from(2).rows
          assert_empty slice.records_from(9).rows
        end

        it "from a record number are numbered from the first record number when assigned in an Array" do
          slice.first_record_number = 51
          slice.records             = rows
          slice.records             = slice.map(&:upcase)
          rest                      = slice.records_from(52)

          assert_equal ["", "JILL,22"], rest.rows
          assert_equal [[nil, 52], [nil, 53]], numbers_of(rest)
          assert_equal %w[Name AGE], rest.header
        end

        it "from a record number keep their header row and format" do
          slice.records = rows
          rest          = slice.records_from(2)

          assert_equal ["", "Jill,22"], rest.rows
          assert_equal [[3, 2], [4, 3]], numbers_of(rest)
          assert_equal %w[Name AGE], rest.header
          assert_equal :csv, rest.format
          assert_equal rows.rows, slice.records_from(1).rows
          assert_empty slice.records_from(4).rows
        end

        it "that cannot be read raise when they are used, rather than when the slice is read" do
          slice.records = rows
          slice.save!
          stored   = slices.collection.find(_id: slice.id).first["records"]
          document = Hash.from_bson(BSON::ByteBuffer.new(stored.data))
          document["s"]["format"] = "no_such_format"
          slices.collection.update_one({_id: slice.id}, {"$set" => {"records" => BSON::Binary.new(document.to_bson.to_s)}})
          found = slices.find(slice.id)

          error = assert_raises(ArgumentError) { found.records }
          assert_includes error.message, "no_such_format"

          found.records = %w[replaced]

          assert_equal %w[replaced], found.records
        end

        it "are saved as binary, so that Rocket Job 7 raises rather than read them as records" do
          slice.records = rows
          slice.save!
          stored   = slices.collection.find(_id: slice.id).first["records"]
          document = Hash.from_bson(BSON::ByteBuffer.new(stored.data))

          assert_kind_of BSON::Binary, stored
          assert_equal RocketJob::Sliced::Slice::ROWS_GUARD, document["r"]
          assert_equal rows.to_h, document["s"]
        end
      end
    end

    describe "a failed slice saved by Rocket Job 7" do
      let(:slices) { RocketJob::Sliced::Slice.with_collection(:slice_test_v7) }

      before do
        slices.delete_all
      end

      # Returns the records of a slice of the supplied class as Rocket Job 7 saved them: as they are, or the BSON of
      # {"r" => records}, compressed, or compressed and encrypted.
      def saved_by_v7(slice_class, records)
        if slice_class == RocketJob::Sliced::CompressedSlice
          BSON::Binary.new(Zlib::Deflate.deflate({"r" => records}.to_bson.to_s))
        elsif slice_class == RocketJob::Sliced::EncryptedSlice
          bson = {"r" => records}.to_bson.to_s
          BSON::Binary.new(SymmetricEncryption.cipher.binary_encrypt(bson, random_iv: true, compress: true))
        else
          records
        end
      end

      [RocketJob::Sliced::Slice, RocketJob::Sliced::CompressedSlice, RocketJob::Sliced::EncryptedSlice].each do |slice_class|
        {
          "lines"  => ["Jack,21", "", "Jill,22"],
          "hashes" => [{"name" => "Jack"}, {"name" => "Jill"}, {"name" => "Joe"}]
        }.each_pair do |kind, records|
          describe "#{slice_class.name.demodulize} of #{kind}" do
            let(:id) { BSON::ObjectId.new }

            let(:slice) do
              slices.collection.insert_one(
                "_id"                      => id,
                "_type"                    => slice_class.name,
                "state"                    => "failed",
                "first_record_number"      => 101,
                "processing_record_number" => 2,
                "failure_count"            => 1,
                "exception"                => {"class_name" => "RuntimeError", "message" => "bad"},
                "records"                  => saved_by_v7(slice_class, records)
              )
              slices.find(id)
            end

            it "reads its records as an Array" do
              assert_instance_of slice_class, slice
              assert_instance_of Array, slice.records
              assert_equal records, slice.to_a
              assert_equal records[1], slice.failed_record
              assert_equal records[1..], slice.records_from(102)
              assert_equal 102, slice.current_record_number
            end

            it "converts the place of the record being processed to its record number, which the next save keeps" do
              assert_equal 102, slice.processing_at_record
              assert_equal 2, slice.processing_record_number
              slice.save!
              stored = slices.collection.find(_id: id).first

              assert_equal 102, stored["processing_at_record"]
              refute stored.key?("processing_record_number")
              assert_equal records[1], slices.find(id).failed_record
            end

            it "saves a replaced or removed record in the same form" do
              slice.replace_record(1, records[0])

              assert_equal records[2], slice.delete_record(2)
              slice.save!
              saved  = slices.find(id)
              stored = slices.collection.find(_id: id).first["records"]

              assert_equal [records[0], records[0]], saved.records
              assert_instance_of Array, saved.records
              if slice_class == RocketJob::Sliced::Slice
                assert_equal [records[0], records[0]], stored
              else
                assert_kind_of BSON::Binary, stored
              end
            end
          end
        end
      end
    end
  end
end

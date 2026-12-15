require "forwardable"
module RocketJob
  module Sliced
    # A slice is an Array of Records, along with meta-data that is used
    # or set during processing of the individual records
    #
    # Note: Do _not_ create instances of this model directly, go via Slices#new
    #       so that the correct collection name is used.
    #
    # Example:
    #   slice = RocketJob::Sliced::Slice.new
    #   slice << 'first'
    #   slice << 'second'
    #   second = slice.at(1)
    #
    #   # The [] operator is for retrieving attributes:
    #   slice['state']
    #
    class Slice
      include RocketJob::Plugins::Document
      include RocketJob::Plugins::StateMachine
      extend Forwardable

      store_in client: "rocketjob_slices"

      # What a worker of Rocket Job 7, which reads the records of a slice from "r", reads in place of the rows of a
      # file, see #records_document: the major version that reads them, which is not a list of records, so that it
      # raises NoMethodError, which fails the slice, rather than processing no records and removing the slice. The
      # slice can be retried once every server runs this version.
      ROWS_GUARD = 8

      # The record number of the first record in this slice.
      # Useful in knowing the line number of each record in this slice
      # relative to the original file that was uploaded. (1-based index)
      field :first_record_number, type: Integer, default: 1

      #
      # Read-only attributes
      #

      # Current state, as set by AASM
      field :state, type: Mongoid::StringifiedSymbol, default: :queued

      # When processing started on this slice
      field :started_at, type: Time

      # Number of times that this job has failed to process
      field :failure_count, type: Integer

      # The record number of the record being processed, or once it is processed, the next one, see
      # #current_record_number. nil until a worker starts on this slice.
      #
      # A record number rather than a place in this slice, so that a record removed before a retry, see #delete_record,
      # does not move it to another record. A failure saves the number of the record in the records as they are stored,
      # since it does not save them, see #save_failure. A slice saved by Rocket Job 7 holds the place instead, which is
      # converted when it is read, see #convert_saved_position.
      field :processing_at_record, type: Integer

      # This name of the worker that this job is being processed by, or was processed by
      field :worker_name, type: String

      # Whether what the records of this slice changed, as an attempt processed them, lasts only once that attempt
      # commits it, see #hold_changes: true from the start of such an attempt with a record left to process, such as one
      # within a transaction, see RocketJob::Plugins::Transaction, until it commits, see #commit_changes, and saved with
      # the failure of the slice when it did not, such as when its transaction rolled back, so that the next attempt
      # processes every record again. nil otherwise.
      field :uncommitted, type: Mongoid::Boolean

      # The id of the upload that inserted this slice, when its uploader named one, so that the slices of that upload
      # can be removed again, see RocketJob::Sliced::Input#delete_upload.
      field :upload_id, type: String

      # The last exception for this slice if any
      embeds_one :exception, class_name: "RocketJob::JobException"

      after_find :parse_records
      after_find :convert_saved_position
      # Every save apart from that of a failure stores the records, see #atomic_updates.
      after_save :forget_removed_places, unless: :saving_failure?

      # State Machine events and transitions
      #
      # Each slice is processed separately:
      #   :queued -> :running -> :completed
      #                       -> :failed     -> :running  ( manual )
      #
      # Slices are processed by ascending _id sort order
      #
      # Note:
      #   Currently all slices are destroyed on completion, so no slices
      #   are available in the completed state
      aasm column: :state, whiny_persistence: true do
        # Job has been created and is queued for processing ( Initial state )
        state :queued, initial: true

        # Job is running
        state :running

        # Job has completed processing ( End state )
        state :completed

        # Job failed to process and needs to be manually re-tried or aborted
        state :failed

        event :start, before: :set_started_at do
          transitions from: :queued, to: :running
        end

        event :complete do
          transitions from: :running, to: :completed
        end

        event :fail, before: :set_exception do
          transitions from: :running, to: :failed
          transitions from: :queued, to: :failed
        end

        event :retry do
          transitions from: :failed, to: :queued
        end
      end

      # Returns whether this is a specialized binary slice for creating binary data from each slice
      # that is downloaded without conversion into output files.
      #
      # Since its text is not converted when it is downloaded, a binary slice writes it in the format and encoding of the
      # output file, which it holds, see RocketJob::Sliced::Output#new.
      def self.binary_format
      end

      # For binary formats only, format the supplied records into the binary format for this slice
      def self.to_binary(_records)
        raise NotImplementedError
      end

      # Returns [Hash] the attributes of a binary slice, see .binary_format, that write its text in the supplied format
      # and encoding of the output file, see RocketJob::Sliced::Output#new. None for other slices.
      def self.binary_attributes(format: nil, encoding: nil) # rubocop:disable Lint/UnusedMethodArgument
        {}
      end

      # `records` array has special handling so that it can be modified in place instead of having
      # to replace the entire array every time. For example, when appending lines with `<<`.
      #
      # Raises the error that reading the saved records raised, see #parse_records, such as for the rows of a file in a
      # format that this process does not have, so that the slice fails when it is processed, rather than the worker
      # that read it.
      def records
        raise(@records_error) if @records_error

        @records ||= []
      end

      # Replace the records within this slice.
      #
      # The rows of a file, see IOStreams::Slice, are assigned as they are, with the line and record number of each row,
      # which each must have, see #records_from. When the slice holds the rows of a file, rows in an
      # Array keep the header row and format that they carry, so that they are still read by them, such as when a copy
      # of them, see #to_a, is changed and assigned back. They do not keep the numbers of each row, which
      # #replace_record and #delete_record do, but are numbered from #first_record_number, without lines, and keep those
      # numbers afterwards. Records that are not rows, such as Hashes, are assigned as they are.
      #
      # Records in an Array that replace records numbered by their place, see #record_number_at, take their places, so
      # the slice keeps the number that it points at, also after the last record. Since records assigned in an Array do
      # not keep the numbers of the rows of a file that they replace, the slice then points at the record in the same
      # place as the row that it was processing, see #processing_at_record, also when the Array holds no record in that
      # place, since they are numbered from #first_record_number by their places, or, when it points after the last
      # row, keeps its distance from the last row that the rows were stored with, so that it points at a record that a
      # callback appends after them, see #<<, such as on the retry of a failure at that record. A failure then saves the
      # record that it points at by the number in the records as they are stored of the record that it replaced, such
      # as the number that a row of a file keeps, also once records were removed before they were assigned, see
      # #save_failure.
      def records=(records)
        unless records.is_a?(Array) || records.is_a?(IOStreams::Slice)
          raise(ArgumentError, "Cannot assign type: #{records.class.name} to records")
        end

        check_record_numbers(records) if records.is_a?(IOStreams::Slice)
        if records.is_a?(Array) && @records.is_a?(IOStreams::Slice)
          index      = current_index if processing_at_record && !@records_error
          after_rows = stored_place_after_rows(index)
          note_replaced_rows
        end
        @records_error = nil
        @records       = rows_of_file?(records) ? rows_like(@records, records) : records
        if after_rows
          self.processing_at_record = first_record_number + place_after_records(after_rows)
        elsif index
          self.processing_at_record = first_record_number + index
        end
      end

      # Returns [Array|IOStreams::Slice] the records of this slice from the record of the supplied record number on, see
      # #record_number_at, such as those that an earlier attempt did not process, see #processing_at_record: from the
      # first record that it still holds at or after it, so from its first record for a number before it, and none
      # after its last.
      #
      # The rows of a file are found by their record numbers, see IOStreams::Slice#from_record, and keep the header row
      # and format that they carry, and the line and record number of each row. Other records are numbered by their
      # place, see #record_number_at.
      def records_from(record_number)
        rows? ? records.from_record(record_number) : records.drop(record_index(record_number))
      end

      # Yields each record that is still to be processed, from the record being processed on, see
      # #processing_at_record, as the supplied input category reads it, through the supplied contract when there is one,
      # see Category::Input#parse_records, with the line of its file that it starts on, or nil when it is not a line of
      # a file, and its record number, see #record_number_at.
      #
      # Points #processing_at_record at each record before it is yielded, and once the block returns, at the next
      # record, since a record that cannot be parsed raises before the category yields it, so that a failure names
      # that record. After the last record it points after it, so that a slice that fails once every record is
      # processed, such as in an after_slice callback, has no failed record, see #failed_record, and its retry
      # processes none of them again, which would add their results to its output a second time.
      #
      # Yields nothing when this slice no longer holds the record that it was processing, nor a record after it, such as
      # once they were removed, see #delete_record.
      #
      # With a contract, see RocketJob::Batch::Contracts, a blank row is skipped, so the slice points at the record that
      # failed by the number that IOStreams' error names, see IOStreams::Errors::RowError#record_number, and after its
      # last row once every record is processed.
      def each_unprocessed_record(category, contract: nil)
        index = current_index
        return if index >= size

        number                    = record_number_at(index)
        self.processing_at_record = number
        records                   = records_after(index)
        records                   = contract_rows(records, number) if contract && !records.is_a?(IOStreams::Slice)
        parsing                   = true
        category.parse_records(records, contract: contract, record_number: number) do |record, line_number, record_number|
          # Only the rows of a file are yielded with their numbers, see #records_from.
          record_number           ||= number
          self.processing_at_record = record_number
          parsing                   = false
          yield(record, line_number, record_number)
          parsing                   = true
          number                    = record_number + 1
          self.processing_at_record = number
        end
        # A contract skips each blank row, which is not yielded, so that the last record yielded may not be the last.
        self.processing_at_record = record_number_at(size - 1) + 1 if contract
      rescue IOStreams::Errors::RowError => e
        # A blank row that a contract skipped may be before the record that failed to parse, which the error names. An
        # error that the block raised, such as from another stream that `#perform` reads, names a record of that stream.
        self.processing_at_record = e.record_number if contract && parsing && e.record_number
        raise
      end

      # Returns [true|false] whether an earlier attempt started on this slice, see #processing_at_record, so that the
      # results of the records that it processed may already be in its output, which a retry adds to, rather than
      # processing them again, see #each_unprocessed_record. It does not depend on where the slice points, which a
      # record removed before a retry can move back to its first record, see #delete_record.
      def partly_processed?
        !processing_at_record.nil?
      end

      # Points this slice back at its first record, as before any attempt processed it, so that the next attempt
      # processes every record again, and the results that it stores replace those that an earlier attempt stored, see
      # #partly_processed?. Such as when what the records changed did not last, see #hold_changes.
      def rewind
        self.processing_at_record = nil
      end

      # Points this slice after its last record, as though the records after the one being processed were processed,
      # and ends the attempt that holds changes, if any, see #hold_changes, so that a failure after it has no failed
      # record, see #failed_record, and its retry processes none of the records again, see #each_unprocessed_record.
      # Such as once a slice callback rescued the exception of a record, which leaves the slice done, see
      # RocketJob::Batch::Worker#rocket_job_process_slice.
      def skip_unprocessed_records
        self.processing_at_record = record_number_at(size - 1) + 1 if size.positive?
        self.uncommitted          = nil
      end

      # Starts an attempt whose changes last only once it commits them, see #commit_changes, such as one within a
      # transaction, see RocketJob::Plugins::Transaction. When an earlier one did not commit, such as when its
      # transaction rolled back, or its server died, nothing that its records changed is left, so this attempt processes
      # every record again, from the first, see #rewind, rather than resuming after the records that it processed.
      #
      # An attempt without a record left to process holds no changes, such as the retry of a slice whose records an
      # earlier attempt committed before it failed, such as in an after_slice callback outside the transaction: none of
      # its records changes anything, so a failure within its transaction leaves the slice after its last record, rather
      # than having the next attempt process every record again.
      def hold_changes
        rewind if uncommitted
        self.uncommitted  = (true if current_index < size)
        @committed_blocks = nil
      end

      # Ends the attempt that #hold_changes started, once what its records changed is committed, so that a failure after
      # it, such as that of an after_slice callback that runs outside the transaction, processes none of them again.
      # Then runs the blocks that waited for the commit, see #once_committed.
      def commit_changes
        self.uncommitted  = nil
        blocks            = @committed_blocks
        @committed_blocks = nil
        blocks&.each(&:call)
      end

      # Runs the block once what the records of this attempt changed lasts: at once, unless the slice holds changes that
      # are not committed, see #hold_changes, when #commit_changes runs it. An attempt that does not commit never runs
      # it, since the next attempt processes the records again. Such as to add the statistics that the records gathered
      # to those of the job, see RocketJob::Batch::Statistics. A slice saved with changes that were not committed holds
      # them until an attempt commits, so an attempt that holds no changes of its own, such as once the job no longer
      # includes RocketJob::Plugins::Transaction, never runs it either.
      def once_committed(&block)
        return yield unless uncommitted

        (@committed_blocks ||= []) << block
      end

      def_instance_delegators :records, :size

      # Appends the supplied record after the records of this slice. A row added to the rows of a file is numbered as
      # the record after the last, see #record_number_at, so that each row has a record number, see #records_from.
      #
      # Returns self, so that appends can be chained.
      def <<(record)
        if rows?
          records.add(record, record_number: size.zero? ? first_record_number : record_number_at(size - 1) + 1)
        else
          records << record
        end
        self
      end
      def_instance_delegators :record_list, :each, :at

      # Appends the supplied records after the records already in this slice, see Slices#append.
      # The rows of a slice of a file, see IOStreams::Slice, such as those that an output category writes, see
      # RocketJob::Category::Output#output_records, are appended to those of this slice, which keep its header row and
      # format.
      def append_records(records)
        existing = self.records
        if existing.is_a?(IOStreams::Slice) && records.is_a?(IOStreams::Slice) && existing.header != records.header
          raise(ArgumentError, "Cannot append the rows of another header row #{records.header.inspect} to the rows of " \
                               "#{existing.header.inspect} in slice #{id}")
        end

        self.records = if existing.is_a?(IOStreams::Slice) && records.is_a?(IOStreams::Slice)
                         existing.with_rows(existing.rows + records.rows, record_number: existing.record_number_at(0) || 1)
                       elsif existing.empty? || records.empty?
                         existing.empty? ? records : existing
                       else
                         existing.to_a + records.to_a
                       end
      end
      def_instance_delegators :record_list, *(Enumerable.instance_methods - Module.methods)

      # Returns [Integer] the record number of the record currently being processed, see #processing_at_record and
      # #record_number_at: the first record that this slice still holds at or after it.
      # Returns nil when it holds none, such as once every record is processed, or once the record being processed and
      # those after it are removed, see #delete_record.
      def current_record_number
        index = current_index
        record_number_at(index) if index < size || processing_at_record.nil?
      end

      # Returns [Integer] the line of its file that the record currently being processed starts on, see
      # #current_record_number and #line_number_at.
      # Returns nil when it is not a line of a file.
      def current_line_number
        line_number_at(current_index)
      end

      # Returns [Integer] the place of the record currently being processed in this slice, see #current_record_number,
      # counting from 1, such as to replace or remove it, see #replace_record and #delete_record, which take its index:
      # this number less 1. One more than #size when this slice no longer holds it, or a record after it.
      # Returns nil until a worker starts on this slice, see #processing_at_record.
      def processing_record_number
        current_index + 1 if processing_at_record
      end

      # Returns [Integer] the record number of the record at the supplied index, counting from 0: its number in its
      # upload, from 1, without the header row of its file, so that a blank row counts.
      #
      # The rows of a file know their own record numbers, see IOStreams::Slice#record_number_at, which they keep when a
      # record is replaced or removed, see #replace_record and #delete_record, including rows assigned in an Array,
      # which are numbered from #first_record_number when they are assigned, see #records=. Other records are numbered
      # by their place in the slice, from #first_record_number.
      def record_number_at(index)
        number = records.record_number_at(index) if rows_at?(index)
        number || (first_record_number + index)
      end

      # Returns [Integer] the line of its file that the record at the supplied index starts on, counting from 1, as a
      # text editor numbers it, so the header row, and the lines of a quoted value with line breaks, count too, see
      # IOStreams::Slice#line_number_at.
      # Returns nil when the record is not a line of a file, such as a record of a query, of Parquet, of a slice saved
      # by Rocket Job 7, or of rows assigned in an Array, see #records=.
      def line_number_at(index)
        records.line_number_at(index) if rows_at?(index)
      end

      # Before Fail save the exception to this slice.
      def set_exception(exc = nil)
        self.exception     = JobException.from_failure(exc, worker_name: worker_name) if exc
        self.failure_count = failure_count.to_i + 1
        self.worker_name   = nil
      end

      # Returns the failed record.
      # Returns [nil] if there is no failed record
      def failed_record
        records[current_index] if exception && processing_at_record
      end

      # Replaces the record at the supplied index, such as a failed record once it is corrected, see #failed_record. The
      # records keep what they hold besides, such as the header row of the rows of a file, see IOStreams::Slice, and the
      # line and record number of each row. Saved with the slice.
      #
      # Raises IndexError when the slice has no record at the index.
      def replace_record(index, record)
        check_record_index(index)
        records[index] = record
      end

      # Removes the record at the supplied index, rather than every record equal to it. The records keep what they hold
      # besides, see #replace_record. Saved with the slice.
      #
      # Returns the record removed.
      # Raises IndexError when the slice has no record at the index.
      #
      # The slice stays on the record being processed, see #processing_at_record, or the record after it once that one
      # is removed. The rows of a file keep their record numbers, so the slice keeps the number that it points at, also
      # that of a row removed, which finds the row after it, see #record_index: the number that a failure saved, which
      # the retry, whose before_slice callbacks remove the same rows again, so resumes at.
      #
      # Records that are numbered by their place, see #record_number_at, are numbered again, so the slice points at the
      # number of the same record, or, when it points after the last record, one nearer for a record removed before it,
      # keeping its distance from the last, so that it points at a record that a callback appends after the removal,
      # see #<<, such as on the retry of a failure at that record. It notes the place in its records as they are stored
      # of each record removed from them, so that a failure, which does not save the records, saves the record that it
      # points at by its number in them, see #save_failure: the retry then resumes at it.
      def delete_record(index)
        check_record_index(index)
        index += size if index.negative?
        return records.delete_at(index) if rows?

        current = current_index if processing_at_record
        record  = records.delete_at(index)
        note_removed_place(index)
        if current && current > size
          self.processing_at_record -= 1
        elsif current
          point_at_index(index < current ? current - 1 : current)
        end
        record
      end

      # Returns [Hash] the slice as a Hash for storage purposes
      # Compresses / Encrypts the slice according to the job setting
      def as_attributes
        attrs            = super
        attrs["records"] = serialize_records if @records
        attrs
      end

      def inspect
        "#{super[0...-1]}, records: #{@records.inspect}, collection_name: #{collection_name.inspect}>"
      end

      # Fail this slice if an exception occurs during processing.
      #
      # Saves only the failure, see #save_failure, rather than the records, which the processing may have changed.
      def fail_on_exception!(re_raise_exceptions = false, &)
        SemanticLogger.named_tagged(slice: id.to_s, &)
      rescue Exception => e
        SemanticLogger.named_tagged(slice: id.to_s) do
          if failed? || !may_fail?
            self.exception = JobException.from_exception(e, worker_name: worker_name)
          else
            # The fail event of the state machine, rather than Kernel#fail, which raises.
            self.fail(e)
          end
          save_failure unless new_record? || destroyed?
          raise e if re_raise_exceptions
        end
      end

      private

      # Always add records to any updates, apart from the save of a failure, see #save_failure.
      def atomic_updates(*args)
        r = super
        (r["$set"] ||= {})["records"] = serialize_records if @records && !@saving_failure
        r
      end

      # Saves the failure of this slice, see #fail_on_exception!: the changes that failing it made, such as to its
      # state, exception, failure count and worker, and to the record that it points at, see #processing_at_record, but
      # not its records, see #atomic_updates. `#perform` receives the records of this slice themselves, such as its
      # Strings, which it can change in place: saving them would retry the changed records, and raise for a record that
      # MongoDB cannot store, such as text made binary, leaving the slice running, without its failure.
      #
      # Since the records stay as they are stored, it saves the record that the slice points at by its number in them,
      # see #stored_place, which differs once records numbered by their place were removed, such as by a before_slice
      # callback, see #delete_record, or replace the rows of a file that rows were removed from, see #records=. The slice
      # still points at the record by its number in the records that it holds, so that it names the same record in them
      # after the failure, see #failed_record, also when it fails again.
      def save_failure
        number                    = processing_at_record
        self.processing_at_record = stored_record_number(number)
        @saving_failure           = true
        save!
      ensure
        @saving_failure           = false
        self.processing_at_record = number
      end

      # Returns [true|false] whether the slice is saving its failure, see #save_failure, which does not store its records.
      def saving_failure?
        @saving_failure
      end

      # Returns [Integer] the number in the records of this slice as they are stored, see #stored_place, of the record
      # with the supplied number in its records as they are now: the same once no place was noted as removed.
      # Returns nil for nil.
      def stored_record_number(number)
        return number unless number && @removed_places

        first_record_number + stored_place(number - first_record_number)
      end

      # Notes the place in the records as they are stored, see #stored_place, of the record removed from the supplied
      # index of records numbered by their place, see #delete_record.
      def note_removed_place(index)
        place   = stored_place(index)
        removed = (@removed_places ||= [])
        removed.insert(removed.bsearch_index { |noted| noted > place } || removed.size, place)
      end

      # Returns [Integer] the place in the records as they are stored, see #stored_place, that this slice points at when
      # it points after the last of the rows of a file that it holds, as the supplied index of the record being
      # processed says, see #current_index, otherwise nil, see #records=.
      def stored_place_after_rows(index)
        stored_place(processing_at_record - first_record_number) if index == size
      end

      # Notes as removed, see #stored_place, the places before the last of the rows of a file that this slice holds that
      # they do not hold, such as those of rows removed, see #delete_record, once records assigned in an Array replace
      # them, see #records=: those are numbered by their place, rather than by the numbers that the rows keep, which
      # find them as they are stored.
      #
      # Keeps the places already noted after the last row that it holds, such as those that records assigned in an Array
      # before noted after their last record, so that a record after the rows is found in the same place in the records
      # as stored as #stored_place_after_rows found it, also when the rows were stored without some numbers.
      def note_replaced_rows
        held            = @records.each.map { |_row, _line_number, number| stored_place(number - first_record_number) }
        last            = held.max || -1
        after_last      = (@removed_places || []).select { |place| place > last }
        @removed_places = (((0..last).to_a - held) + after_last).presence
      end

      # Returns [Integer] the place, counting from 0, in the records of this slice as they are stored, of the record at
      # the supplied place in its records as they are now: one further for each place noted as removed at or before it,
      # see #note_removed_place and #note_replaced_rows, in the order of their places, also for a place after the last
      # record. The place of a row of a file is that of its record number from #first_record_number, by which it is
      # found as it is stored, see #record_index.
      #
      # The places noted are in order, each noted once, so those that it counts come before those that it does not:
      # the place noted at an index counts when it is at or before the supplied place plus that index, and a binary
      # search finds the first that does not, rather than counting each removal of many.
      def stored_place(place)
        return place unless @removed_places

        place + ((0...@removed_places.size).bsearch { |index| @removed_places[index] - index > place } ||
                 @removed_places.size)
      end

      # Returns [Integer] the place, counting from 0, in the records of this slice as they are now, of the supplied place
      # in its records as they are stored, after the last record that it holds, see #stored_place: one nearer for each
      # place noted as removed before it, see #records=.
      def place_after_records(stored)
        removed = @removed_places || []
        stored - (removed.bsearch_index { |noted| noted >= stored } || removed.size)
      end

      # Forgets the places noted as removed, see #stored_place, once the records as they are now are those stored, such
      # as once they are saved or read.
      def forget_removed_places
        @removed_places = nil
      end

      def parse_records
        stored = attributes.delete("records")
        read_records do
          stored.is_a?(BSON::Binary) ? records_from_document(Hash.from_bson(BSON::ByteBuffer.new(stored.data))) : stored
        end
      end

      # A slice saved by Rocket Job 7 holds the place in the slice of the record being processed, counting from 1, under
      # "processing_record_number", rather than its record number, see #processing_at_record. Rocket Job 7 numbered
      # each record by its place, from #first_record_number, so the place gives the record number that it meant. The
      # next save of this slice unsets it.
      #
      # Rocket Job 7 saved its records in an Array, see #records_from_document, so their numbers need not be read,
      # which would raise here for records that cannot be read, see #read_records.
      def convert_saved_position
        position = attributes["processing_record_number"]
        return if position.nil?

        self.processing_at_record ||= first_record_number + position - 1
        remove_attribute("processing_record_number")
      end

      # Returns [Integer] the index of the record currently being processed, see #current_record_number: the first
      # record that this slice still holds at or after #processing_at_record, or #size when it holds none.
      def current_index
        processing_at_record ? record_index(processing_at_record) : 0
      end

      # Returns [IOStreams::Slice] the supplied records of this slice, which are not the rows of a file, such as those of
      # `upload_slice`, as rows of the form that they are in, Hashes or Arrays, numbered from the supplied record number,
      # so that an input category reads them through a contract, see #each_unprocessed_record.
      #
      # Raises ArgumentError for other records, such as Strings written without a format, or the lines that Rocket Job 7
      # uploaded, which only the header row that it kept in the category could read.
      def contract_rows(records, record_number)
        format = [Hash, Array].find { |kind| records.all? { |record| record.nil? || record.is_a?(kind) } }
        unless format
          raise(ArgumentError, "Only records that are Hashes or Arrays, such as those of upload_slice, are read through " \
                               "an input contract, not records without a format, such as Strings, see " \
                               "#{self.class.name}##{id}")
        end

        # A record whose values are all nil is kept, as a typed row is, see IOStreams::Slice#blank_rows?.
        IOStreams.slice("rows" => records.to_a, "format" => format.name.downcase, "blank_rows" => false,
                        "record_number" => record_number)
      end

      # Returns [Array|IOStreams::Slice] the records of this slice from the supplied index on, which keep their numbers,
      # see IOStreams::Slice#drop.
      def records_after(index)
        index.zero? ? records : records.drop(index)
      end

      # Points #processing_at_record at the record at the supplied index, unless this slice holds no record there, such
      # as once the record being processed and those after it are removed, when it is left as it is.
      def point_at_index(index)
        self.processing_at_record = record_number_at(index) if index < size
      end

      # Returns [Integer] the index of the first record that this slice holds at or after the supplied record number,
      # see #records_from, or #size when it holds none.
      #
      # Counts the rows before it, rather than copying the rows from it, see #records_from, which finds the same row,
      # since every row of a file has a record number, see #records=.
      def record_index(record_number)
        return (record_number - first_record_number).clamp(0, size) unless rows?

        index = 0
        records.each do |_row, _line_number, number|
          break if number >= record_number

          index += 1
        end
        index
      end

      # Raises ArgumentError when a row of the supplied rows of a file has no record number, see #records=, rather than
      # numbering it, since #first_record_number may not be set yet, such as when it is assigned after the records.
      def check_record_numbers(rows)
        return if rows.each.none? { |_row, _line_number, number| number.nil? }

        raise(ArgumentError, "Each row of a slice of a file needs a record number, so that a retry can resume at it: " \
                             "supply them, such as with IOStreams::Slice.new(rows, record_number: 1, ...)")
      end

      # Sets the records to those that the block reads from the saved document, as they are stored, see #stored_place.
      # An error that reading them raises is held, and raised when the records are used, see #records, rather than by the
      # query that read this slice, since a worker reads it after claiming it, outside of the processing that fails the
      # slice.
      def read_records
        forget_removed_places
        @records_error = nil
        @records       = yield
      rescue StandardError => e
        @records_error = e
        @records       = nil
      end

      # The rows of a file are saved as the binary BSON of their document, see #records_document, so that a worker of
      # Rocket Job 7 does not read the Hash that holds them as records. Other records are saved as they are.
      def serialize_records
        rows? ? BSON::Binary.new(records_document.to_bson.to_s) : records.mongoize
      end

      # Returns [true|false] whether the records are the rows of a file, see IOStreams::Slice, which carry the header
      # row of their file and its format, so that they are read by them, see RocketJob::Category::Input#parse_records.
      def rows?
        records.is_a?(IOStreams::Slice)
      end

      # Returns [true|false] whether the supplied records replace the rows of a file that this slice holds with other
      # rows, see #records=, rather than with a slice of rows of their own, or with records that are not rows: Hashes.
      def rows_of_file?(records)
        @records.is_a?(IOStreams::Slice) && !records.is_a?(IOStreams::Slice) && records.none?(Hash)
      end

      # Returns [true|false] whether the slice holds the rows of a file, see IOStreams::Slice, with a row at the supplied
      # index, counting from 0, so that they answer its numbers, see #record_number_at and #line_number_at.
      def rows_at?(index)
        rows? && index >= 0 && index < records.size
      end

      # Returns [Array] the records, or the rows of a file without their numbers, see IOStreams::Slice#rows, which is not
      # an Array, so that the records of every slice are read with the methods of an Array, such as #each and #to_a.
      def record_list
        rows? ? records.rows : records
      end

      # Raises IndexError, as Array#fetch does, when the slice has no record at the supplied index, which counts from
      # the end when it is negative.
      def check_record_index(index)
        count = size
        return if index.is_a?(Integer) && index >= -count && index < count

        raise(IndexError, "index #{index} outside of the records of the slice: #{-count}...#{count}")
      end

      # Returns [IOStreams::Slice] the supplied rows, described as the supplied rows of a file are, such as by their header
      # row and format, see IOStreams::Slice#with_rows, and numbered from #first_record_number, as
      # #record_number_at numbers records, so that each row has a record number, see #records_from.
      def rows_like(slice, rows)
        rows.empty? ? slice.with_rows(rows) : slice.with_rows(rows, record_number: first_record_number)
      end

      # Returns [Hash] the document that holds the records: the rows of a file as the Hash that they return, see
      # IOStreams::Slice#to_h, which this slice does not read, under "s", with ROWS_GUARD under "r"; otherwise the
      # records under "r".
      def records_document
        rows? ? {"r" => ROWS_GUARD, "s" => records.to_h} : {"r" => records.to_a}
      end

      # Returns [Array] the records that the supplied document holds, see #records_document.
      def records_from_document(document)
        document.key?("s") ? IOStreams.slice(document["s"]) : document["r"]
      end

      # Before Start
      def set_started_at
        self.started_at = Time.now
      end
    end
  end
end

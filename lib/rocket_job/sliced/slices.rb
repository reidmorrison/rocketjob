module RocketJob
  module Sliced
    class Slices
      extend Forwardable
      include Enumerable
      include SemanticLogger::Loggable

      attr_accessor :slice_class, :slice_size, :collection_name
      attr_reader :all

      # Parameters
      #   collection_name: [String]
      #     Name of the collection to create
      #   slice_size: [Integer]
      #     Number of records to store in each slice
      #     Default: 100
      #   slice_class: [class]
      #     Slice class to use to hold records.
      #     Default: RocketJob::Sliced::Slice
      def initialize(collection_name:, slice_class: Sliced::Slice, slice_size: 100)
        @slice_class     = slice_class
        @slice_size      = slice_size
        @collection_name = collection_name

        # Using `Sliced::Slice` avoids having to add `_type` as an index when all slices are the same type anyway.
        @all = Sliced::Slice.with_collection(collection_name)
      end

      def new(params = {})
        slice_class.new(params.merge(collection_name: collection_name))
      end

      def create(params = {})
        slice = new(params)
        slice.save
        slice
      end

      def create!(params = {})
        slice = new(params)
        slice.save!
        slice
      end

      # Returns output slices in the order of their id
      # which is usually the order in which they were written.
      def each(&)
        all.sort(id: 1).each(&)
      end

      # Insert a new slice into the collection
      #
      # Returns [RocketJob::Sliced::Slice] the slice inserted
      #
      # Parameters
      #   slice [RocketJob::Sliced::Slice | Array]
      #     The slice to write to the slices collection
      #     If slice is an Array, it will be converted to a Slice before inserting
      #     into the slices collection
      #
      #   input_slice [RocketJob::Sliced::Slice]
      #     The input slice to which this slice corresponds
      #     The id of the input slice is copied across
      #     When the collection already holds a slice of that id, this slice replaces it, since it holds the output of
      #     every record of the input slice, which was processed again from its first record, such as after an earlier
      #     attempt that stored the output of some of its records, and stopped before the input slice failed. An attempt
      #     that adds to the output of an earlier one appends to it instead, see #append.
      #     A warning is logged that the slice was replaced.
      #
      # Note:
      #   `slice_size` is not enforced.
      #   However many records are present in the slice will be written as a
      #   single slice to the slices collection
      #
      def insert(slice, input_slice = nil)
        slice = new(records: slice) unless slice.is_a?(Slice)

        # Retain input_slice id in the new output slice
        if input_slice
          slice.id                  = input_slice.id
          slice.first_record_number = input_slice.first_record_number
        end

        begin
          slice.save!
        rescue Mongo::Error::OperationFailure => e
          raise(e) unless e.message.include?("E11000")

          if input_slice
            logger.warn "Replaced the output that an earlier attempt stored for slice# #{slice.id}"
            slice.upsert(replace: true)
          else
            # Ignore duplicates since it means the job was restarted
            logger.warn "Skipped already processed slice# #{slice.id}"
          end
        end
        slice
      end

      def insert_many(slices)
        documents = slices.collect(&:as_document)
        all.collection.insert_many(documents) if documents.present?
      end

      # Append to an existing slice if already present
      def append(slice, input_slice)
        existing_slice = all.where(id: input_slice.id).first
        return insert(slice, input_slice) unless existing_slice

        existing_slice.append_records(slice.is_a?(Slice) ? slice.records : slice)
        existing_slice.save!
        existing_slice
      end

      alias << insert

      # Index for find_and_modify only if it is not already present
      def create_indexes
        # Once, until this collection is dropped, see #drop, since an upload, and each slice that `upload_slice`
        # uploads, see Sliced::Input#upload_slice, asks for them.
        return if @indexes_created

        missing =
          begin
            all.collection.indexes.none? { |i| i["name"] == "state_1__id_1" }
          rescue Mongo::Error::OperationFailure
            true
          end
        all.collection.indexes.create_one({state: 1, _id: 1}, unique: true) if missing
        @indexes_created = true
      end

      # Returns the records of the first slice that holds any, in `_id` order, such as to check the format they were
      # written in, see RocketJob::Category::Output#check_download, or nil when no slice holds records.
      def first_records
        detect { |slice| slice.size.positive? }&.records
      end

      # Forward additional methods.
      def_instance_delegators :@all, :collection, :count, :delete_all, :find, :nor, :not, :or, :to_a, :where

      # Drop this collection when it is no longer needed
      def drop
        all.collection.drop
        @indexes_created = false
      end

      # Forwardable generates invalid warnings on these methods.
      def completed
        all.completed
      end

      def failed
        all.failed
      end

      def queued
        all.queued
      end

      def running
        all.running
      end

      # Mongoid does not apply ordering, add sort
      def first
        all.sort("_id" => 1).first
      end

      def last
        all.sort("_id" => -1).first
      end

      # Returns [Hash<String, Integer>] how many slices are in each state, such as `{"queued" => 12, "running" => 3}`,
      # with one aggregation over the collection, sorted by state first, so that MongoDB counts them from the index on
      # their state, see #create_indexes, rather than read every slice and its records.
      def state_counts
        all.collection.aggregate([{"$sort" => {"state" => 1}}, {"$group" => {"_id" => "$state", "count" => {"$sum" => 1}}}]).
          to_h { |group| [group["_id"].to_s, group["count"]] }
      end

      # Returns [Array<Struct>] grouped exceptions by class name,
      # and unique exception messages by exception class.
      #
      # Each struct consists of:
      #   class_name: [String]
      #     Exception class name.
      #
      #   count: [Integer]
      #     Number of exceptions with this class.
      #
      #   messages: [Array<String>]
      #     Unique list of error messages.
      def group_exceptions
        result_struct = Struct.new(:class_name, :count, :messages)
        result        = all.collection.aggregate(
          [
            {
              "$match" => {state: "failed"}
            },
            {
              "$group" => {
                _id:      {error_class: "$exception.class_name"},
                messages: {"$addToSet" => "$exception.message"},
                count:    {"$sum" => 1}
              }
            }
          ]
        )
        result.collect do |errors|
          result_struct.new(errors["_id"]["error_class"], errors["count"], errors["messages"])
        end
      end
    end
  end
end

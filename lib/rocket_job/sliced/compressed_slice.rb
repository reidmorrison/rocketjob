require "zlib"
module RocketJob
  module Sliced
    # Compress the records within a slice
    class CompressedSlice < ::RocketJob::Sliced::Slice
      private

      def parse_records
        # A slice without records is saved as an empty array, see #serialize_records. One read without its records, such
        # as with `only`, has none, which leaves them as saved when it is saved, unless they are read or changed first.
        binary = attributes.delete("records")
        return @records = binary unless binary.is_a?(BSON::Binary)

        # Convert BSON::Binary to a string
        compressed_str   = binary.data
        decompressed_str = Zlib::Inflate.inflate(compressed_str)
        @records         = Hash.from_bson(BSON::ByteBuffer.new(decompressed_str))["r"]
      end

      def serialize_records
        return [] if @records.nil? || @records.empty?

        # Convert slice of records into a single string
        str = {"r" => records.to_a}.to_bson.to_s

        data = Zlib::Deflate.deflate(str)
        BSON::Binary.new(data)
      end
    end
  end
end

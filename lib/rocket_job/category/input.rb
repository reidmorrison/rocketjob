module RocketJob
  module Category
    # Define the layout for each category of input or output data
    class Input
      include SemanticLogger::Loggable
      include Plugins::Document
      include Category::Base

      embedded_in :job, class_name: "RocketJob::Job", inverse_of: :input_categories

      # The fields that an upload sets, see #upload_state.
      UPLOAD_FIELDS = %w[file_name format].freeze
      private_constant :UPLOAD_FIELDS

      # Where the upgrade guide says what replaces the `mode` of a category, and the `stream_mode:` of an upload, which
      # Rocket Job v8 removed, see #validate_rows.
      VALIDATE_ROWS_GUIDE = "https://rocketjob.reidmorrison.com/upgrading.html#replace-the-hash-mode-with-validate_rows".freeze

      # The values of the `mode` that Rocket Job 7 saved, which v8 removed, that are read as the `validate_rows` that
      # replaces it, see #convert_saved_mode: "hash", and "line", the default, which had no effect.
      CONVERTED_MODES = %w[hash line].freeze
      private_constant :CONVERTED_MODES

      # Replaces each non-printable character, other than line endings, with a space.
      FIXED_WIDTH_CLEANER = ->(data, _replace) { data.gsub(/[^[:print:]\r\n]/, " ") }
      private_constant :FIXED_WIDTH_CLEANER

      # The number of records in each slice of an upload into this input category, which a worker processes together.
      # An Integer greater than 0.
      field :slice_size, type: Integer, default: 100
      validates_presence_of :slice_size
      validates_numericality_of :slice_size, only_integer: true, greater_than: 0, allow_nil: true

      # The header row of a file that Rocket Job 7 uploaded in a tabular format without a schema, such as CSV, with each
      # column cleansed, such as `first_name` for the column `First Name`, which the workers read each of its lines by,
      # see #parse_saved_records. Rocket Job v8 does not set them, since each slice of a file holds its header row instead, see
      # #copy_slices.
      #
      # Rocket Job v8 removed setting them for a file without a header row, see .removed_option_names, so an upload
      # raises while they are set, see #check_columns_not_set. Describe the columns of such a file with a schema with
      # `"header" => false` instead.
      field :columns, type: Array

      # Whether `#upload` parses each row of a file in this category's format, see #format, as it uploads it, so that a
      # file with a row that cannot be read, or with a value that is not valid for its field, see #schema, is rejected
      # before any of it is processed. The slices still hold the lines, which the workers parse, see #copy_slices.
      #
      # Use it when the entire file must be validated before processing is started, and upload time is not important,
      # since the rows are parsed one after another while the file is uploaded.
      #
      # Needs a format: a category without one uploads the text of each row of a file as it is, see #copy_slices, and
      # each record that the block of an upload writes as it is, see #write_slices, which are not parsed. Only a file,
      # and the lines that the block of an upload writes, are validated: a query or a range uploads values, rather than
      # the rows of a file, see RocketJob::Batch::IO#upload.
      #
      # Replaces the `mode` of Rocket Job 7, which v8 removed, see .removed_option_names: a category that Rocket Job 7
      # saved with `mode: :hash` and a format is read with `validate_rows: true`, see #convert_saved_mode, as are the
      # properties of such a category that a Dirmon entry or an UploadFileJob saved, see #convert_saved_properties.
      #
      # Default: nil, so that a category saved with `validate_rows: false` and `mode: :hash` is read with false.
      field :validate_rows, type: ::Mongoid::Boolean
      validate :validate_rows_has_format

      # Reads the `mode` of a category that Rocket Job 7 saved, which v8 removed, see .removed_option_names.
      after_initialize :convert_saved_mode

      # What `#upload` does with each character of a file that is not valid in the file's encoding, see #encoding, or of
      # a line that the block of an upload writes in this category's format that is not valid in the line's encoding,
      # see #write_slices:
      #   :remove
      #     Removes it.
      #   :replace
      #     Replaces it with U+FFFD, the Unicode replacement character, so that it can be seen in the record.
      #   :raise
      #     Raises IOStreams::Errors::InvalidEncoding, which names the byte offset and line of the first one, and
      #     uploads nothing.
      #   nil
      #     The format's own: tabular formats, such as CSV, remove it, while fixed width files and lines raise.
      #
      # A `replace:` set on the path supplied to `#upload` is used instead. It applies only to the text of a file, see
      # #upload_path: not to the rows of Parquet, which are not text, nor to the CSV text that IOStreams makes of the
      # cells of a spreadsheet. The records that the block of an upload writes into a category without a format, or in
      # a format whose rows are not lines, such as :hash, are uploaded as they are, see Sliced::Writer::Input, so text
      # in them that is not valid UTF-8 raises.
      # Default: nil
      field :invalid_characters, type: ::Mongoid::StringifiedSymbol
      validates_inclusion_of :invalid_characters, in: [nil, :remove, :replace, :raise]

      validates_inclusion_of :serializer, in: %i[none compress encrypt]

      # Returns [Array<String>] the names of the options of an input category that Rocket Job v8 removed, see
      # Category::Base.removed_option_names: its column options, `allowed_columns`, `required_columns`, `skip_unknown`
      # and `header_cleanser`, the `columns` of a file without a header row, which an application can no longer set,
      # see #columns, and `mode`, which `validate_rows` replaces, see #validate_rows.
      def self.removed_option_names
        super + %w[allowed_columns required_columns skip_unknown header_cleanser columns mode]
      end

      # Returns [String] the message that says that the supplied options were removed, see
      # Category::Base.removed_options_message, and for `mode`, what to use instead.
      def self.removed_options_message(names)
        return super unless names.include?("mode")

        mode = "mode: was removed in Rocket Job v8: use validate_rows: true in place of mode: :hash, which parses " \
               "each row of a file in the category's format when it is uploaded, and remove mode: :array, since the " \
               "workers parse the lines of a file in the category's format, see #{VALIDATE_ROWS_GUIDE}"
        names == ["mode"] ? mode : "#{super(names - ['mode'])}. #{mode}"
      end

      # Returns [true|false] whether the supplied value of the named removed option is set, rather than blank, or at its
      # default, see Category::Base.removed_options: `skip_unknown` when true, `header_cleanser` when :none, and `mode`
      # when it is not blank or :line, so that a value that Rocket Job 7 did not accept either, such as :hashes, raises
      # too, otherwise when it is not blank.
      def self.removed_option_set?(name, value)
        case name
        when "skip_unknown"
          [true, "true"].include?(value)
        when "header_cleanser"
          value.to_s == "none"
        when "mode"
          value.present? && value.to_s != "line"
        else
          super
        end
      end
      private_class_method :removed_option_set?

      # Returns [Hash] the supplied properties of this category that a Dirmon entry or an UploadFileJob saved before
      # Rocket Job v8, see Category::Base#convert_saved_properties, with the `mode` that v8 removed replaced by the
      # `validate_rows` that replaces it, as for a category that Rocket Job 7 saved, see #convert_saved_mode. This
      # category is the one that the properties are merged into, see #merge_properties, so its format and
      # `validate_rows` apply when the properties do not set them. The keys of converted properties are Strings, as
      # they are saved.
      #
      # Any other `mode`, such as :array, is kept, so that the properties are reported as not valid, see
      # #property_errors.
      def convert_saved_properties(properties)
        mode = properties["mode"] || properties[:mode]
        return properties unless CONVERTED_MODES.include?(mode.to_s)

        properties    = properties.stringify_keys.except("mode")
        validate_rows = properties.key?("validate_rows") ? properties["validate_rows"] : self.validate_rows
        format        = properties.key?("format") ? properties["format"] : self.format
        properties["validate_rows"] = true if mode_validates_rows?(mode, format, validate_rows)
        properties
      end

      # Yields each record of the supplied records of a slice of this category, as `#perform` receives it. The rows of a
      # file, see IOStreams::Slice, are read by IOStreams by the header row and format that they carry, with this
      # category's schema when it has one, see #schema, and are each yielded with the line of their file that they
      # start on, or nil when it is not a line of a file, and their record number, as the slice holds them, see
      # IOStreams::Stream#each_with_numbers. Otherwise the records are those of a slice that Rocket Job 7 uploaded, or
      # that `upload_slice` uploaded, see #parse_saved_records, and are yielded with no line or record number, which the
      # slice fills in, see Sliced::Slice#each_unprocessed_record. A blank row is nil, apart from a line of the :text
      # format without a schema.
      #
      # With a contract, see RocketJob::Batch::Contracts, IOStreams reads every record through it, see
      # IOStreams::Stream#as, and yields a record of the contract, skipping each blank row, which still counts as a
      # record. The records must then be the rows of a slice, see Sliced::Slice#each_unprocessed_record.
      #
      # A record that cannot be parsed raises before it is yielded, after the records before it, so that the caller
      # knows which record failed. The supplied record number is that of the first of records that are not the rows of a
      # slice, which IOStreams names in its error for one that it cannot parse, see #parse_saved_records.
      #
      # Raises ArgumentError when this category was saved before Rocket Job v8 with an option that v8 removed that
      # changes how its records are read, see #check_read_options.
      def parse_records(records, contract: nil, record_number: nil, &)
        return parse_saved_records(records, record_number: record_number, &) unless contract || records.is_a?(IOStreams::Slice)
        return parse_rows(records, &) if !contract && rows_parsed_alone?(records)

        check_read_options
        stream = IOStreams.stream(records).schema(schema_descriptor)
        contract ? stream.as(contract).each_with_numbers(:record, skip_blanks: true, &) : stream.each_with_numbers(:hash, &)
      end

      # Returns the supplied record of a slice that Rocket Job 7 uploaded, or that `upload_slice` uploaded, as `#perform`
      # receives it, see #parse_saved_records.
      def parse(record)
        parse_saved_records([record]) { |parsed, _line, _number| return parsed }
      end

      # Yields each of the supplied records, which are not the rows of an IOStreams::Slice, as `#perform` receives it,
      # with no line or record number, so that an Array record is not spread over the arguments of a block that takes
      # them, see Sliced::Slice#each_unprocessed_record. They are those of a slice that Rocket Job 7 uploaded, or that
      # `upload_slice` uploaded, or that the block of an upload writes into a category without a format.
      #
      # They are kept as they are in a category without a format, or in the :text format without a schema, whose records
      # are the lines of a file, a blank line too. A Hash is kept as it is with a schema too, since it was parsed when it
      # was uploaded, such as by Rocket Job 7 in its :hash mode. Otherwise IOStreams reads them together, as it reads the
      # rows of a file, see #saved_records_stream, numbered from the supplied record number, which IOStreams names in its
      # error for a record that it cannot parse. A blank record, such as nil, "" or {}, is nil, as Rocket Job 7 parsed it,
      # whatever the format and columns, so IOStreams reads each run of records between them.
      #
      # Raises ArgumentError when this category was saved before Rocket Job v8 with an option that v8 removed that
      # changes how its records are read, see #check_read_options, when it holds columns that are not the header row of
      # a file, see #check_header_row, or for records that its format cannot read, such as the lines of CSV without
      # columns or a schema, which name the keys of their records, or records of more than one kind, such as Strings and
      # Hashes.
      def parse_saved_records(records, record_number: nil, &)
        kept = !tabular? || (format == :text && schema.blank?)
        return records.each { |record| yield(record, nil, nil) } if kept

        if schema.present? && records.all? { |record| record.nil? || record.is_a?(Hash) }
          return records.each { |record| yield(record.presence, nil, nil) }
        end

        check_read_options
        check_header_row if columns.present? && schema.blank?
        parse_record_runs(records, record_number || 1, &)
      end

      def data_store(job)
        RocketJob::Sliced::Input.new(
          collection_name: build_collection_name(:input, job),
          slice_class:     serializer_class,
          slice_size:      slice_size
        )
      end

      # Returns [Array<Exception>] why the supplied file cannot be read through the supplied contract, as an upload into
      # this category would read it, see #upload_path, such as by its format and schema, see
      # IOStreams::Stream#contract_errors, reading only the start of the file. Empty without a format, whose records are
      # not read by their columns. It sets the file name, and a format of :auto, as an upload does, so ask a copy of the
      # category, see RocketJob::Batch::Contracts.input_contract_errors.
      def contract_errors(path, contract, original_file_name: nil)
        path = upload_path(path, original_file_name: original_file_name)
        tabular? ? path.as(contract).contract_errors : []
      end

      # Returns [Array<Exception>] why the files that this category's schema reads would not meet the supplied contract,
      # see IOStreams::Schema#contract_errors, such as a field that the contract requires and the schema does not, or a
      # field whose type never fits, without a file. Empty without a schema, for a schema that is not valid, which
      # #schema_valid reports, and for a schema held in a file, at a path or url, which is not read until an upload,
      # since its store may not be available.
      def schema_contract_errors(contract)
        return [] unless schema.is_a?(Hash) && schema.present?

        tabular_schema.contract_errors(contract)
      rescue ArgumentError
        # A schema that is not valid is reported as such, see #schema_valid.
        []
      end

      # Returns [IOStreams::Path] of file to upload.
      # Auto-detects file format from file name when format is :auto.
      def upload_path(stream = nil, original_file_name: nil)
        unless stream || file_name
          raise(ArgumentError, "Either supply a file name to upload, or set input_collection.file_name first")
        end

        path           = IOStreams.new(stream || file_name)
        path.file_name = original_file_name if original_file_name
        self.file_name = path.file_name

        detect_format(path)

        # Read tabular input in its format, so that IOStreams reads it in the format's encoding, such as ASCII for
        # fixed width, and splits its lines where the format expects. An encoding set on the supplied path is kept,
        # since only the caller knows how the file was written.
        if tabular?
          path.format(format)
          # The fields of the records, and the position of each field of a fixed width file, so that IOStreams matches
          # the header row to the fields, and reads typed values in their columns, see #copy_slices. The schema is read
          # once, see #schema_descriptor, for the workers too, which read each slice with it, see #parse_records, so that
          # another schema cannot be set on the supplied path, also when this category has none.
          check_path_schema(path)
          path.schema(schema_descriptor) if schema.present?
        end

        # Only the text of a file has an encoding, and is cleaned, see Category::Base#text_of_file?: not the rows of
        # Parquet, which are not text, nor the CSV text that IOStreams makes of the cells of a spreadsheet.
        return path unless text_of_file?(path)

        # Read the file in this category's encoding, unless the caller set one on the path, see #encoding.
        apply_encoding(path)
        path.encoding(cleaner: upload_cleaner) if tabular?
        apply_invalid_characters(path)
        path
      end

      # Writes the file that the supplied path reads, see #upload_path, to the supplied store of slices, see
      # Sliced::Writer::Input, in slices of up to `slice_size` rows, as IOStreams reads them, see
      # `IOStreams::Stream#each(:slice)`:
      # - In a format whose rows are lines of text, such as CSV or JSON, the lines of the file, after its header row,
      #   which IOStreams matches to the fields of the schema, when there is one, so that a file whose columns do not
      #   match raises IOStreams::Errors::InvalidHeader before any slice. Each slice carries the header row of its file,
      #   so that more than one file can be uploaded into this category, and the workers read each row by it, see
      #   #parse_records.
      # - In a format whose rows are values, such as :hash or Parquet, the typed records of the file, as IOStreams reads
      #   them, in a store of the :hash format, or the rows of the :array format, see #typed_target.
      # - Without a format, the text of each row of the file, as it is, in the IOStreams :text format, since the
      #   records of this category are not parsed, see #parse, also when the file name gives a format, such as `.csv`:
      #   each line of a file, with its line, and the CSV text of each row of a spreadsheet, its header row too, as
      #   Rocket Job 7 uploaded it, which IOStreams splits by its quotes, so that a cell that holds a line break stays in
      #   its row.
      #
      # When `validate_rows` is true, see #upload_validates_rows?, IOStreams also parses each row before its slice is
      # written, so that a file with a value that is not valid raises before it is processed. Each slice still holds
      # the rows as they are.
      #
      # With a contract, see RocketJob::Batch::Contracts, the columns of the file are checked against it before the first
      # slice is written, see #slice_target, and in a format whose rows are values, the types that the file declares,
      # such as those of Parquet, see #check_contract, so that a file that the workers could not read raises
      # IOStreams::Errors::InvalidHeader or IOStreams::Errors::IncompatibleType, and nothing is uploaded. A category
      # without a format raises ArgumentError, since a contract cannot read the text of each row. The rows of a query,
      # whose values a contract would convert as they are written, are checked by the workers instead.
      #
      # Raises ArgumentError when this category cannot read a file, see #slice_target.
      def copy_slices(path, writer, validate_rows: nil, contract: nil)
        validate = upload_validates_rows?(validate_rows)
        return slice_target(writer, contract).copy_from(path, mode: :line, validate: validate) if formatted?

        if contract
          unless tabular?
            raise(ArgumentError, "Input category #{name} has no format, so that its input contract cannot read the " \
                                 "columns of a file: set its format, such as :auto")
          end

          check_contract(path, contract)
        end
        return typed_target(writer).copy_from(path, mode: typed_mode, validate: validate) if tabular?

        # The :text format holds the text of each row as it is, also when the file name gives a format, such as `.csv`.
        IOStreams.stream(writer).copy_from(path.format(:text), mode: :line)
      end

      # Writes the rows of the supplied stream of a query, such as of an Active Record relation, see `IOStreams.stream`,
      # to the supplied store of slices, see Sliced::Writer::Input: in this category's format, such as the lines of CSV
      # after the names of the columns, as a file of the query would hold them, by this category's schema, otherwise by
      # the schema of the columns of the query, so that the workers read them as the rows of a file. Without a format,
      # IOStreams holds the typed values of each row after the names of the columns, see #rows_target, and the record
      # of each row is the value of its column when it has one, otherwise an Array of its values, see #parse_rows.
      def copy_rows(stream, writer)
        detect_format(file_name)
        rows_target(writer).copy_from(stream, mode: :array)
      end

      # Yields the writer of the rows of a query, such as of a Mongoid criteria, see Sliced::Input#upload_mongo_query,
      # which takes the names of the columns first, with `#write_header(columns)`, and then each row as an Array of its
      # values, with `<<`, which IOStreams writes to the supplied store of slices, see Sliced::Writer::Input, as
      # #copy_rows does.
      def write_rows(writer, &)
        detect_format(file_name)
        rows_target(writer).writer(:array, &)
      end

      # Yields to the supplied block of an upload, see RocketJob::Batch::IO#upload, the writer of the lines of a file,
      # such as its header row followed by its rows, which IOStreams writes to the supplied store of slices, see
      # Sliced::Writer::Input, as it reads the slices of a file, see #copy_slices: the header row is read from the first
      # lines, and matched to the fields of the schema, and each slice holds it. A format of :auto is replaced with that
      # of the file name of the upload, otherwise CSV, as for a file, see #upload_path.
      #
      # IOStreams reads the lines as UTF-8 text, as it reads a file: a line in another encoding, such as Windows-1252, is
      # converted to UTF-8, and the bytes of a binary line are read as UTF-8. Each character that is not valid in its
      # line's encoding is removed or replaced, or raises IOStreams::Errors::InvalidEncoding, as #invalid_characters
      # says. The error names the byte offset and line that reading the lines from a file would, counting the header
      # row, and nothing is uploaded. Each row is then cleaned as the text of a file is, see #upload_cleaner.
      #
      # When `validate_rows` is true, see #upload_validates_rows?, IOStreams also parses each line, after the header row,
      # before its slice is written.
      #
      # In a format whose rows are values, the block writes Hashes, for :hash and Parquet, or for :array, Arrays after a
      # header row, which IOStreams holds as they are, see #typed_target. Without a format, the block writes each record
      # as it is, whatever it is, to the store of slices itself, see Sliced::Writer::Input#<<, which `#perform`
      # receives, see #parse.
      #
      # In a format whose rows are lines, such as CSV or JSON, the block can also write Hashes, or Arrays after a header
      # row, as the first record it writes says, see FirstRecordWriter, which IOStreams holds as they are, without the
      # cleaning and replacement of the text of lines, in a :hash or :array store,
      # as it does for a format whose rows are values, see #typed_target, and the workers read by this category's
      # schema. Records of another kind than the first raise.
      #
      # With a contract, the header row of the lines that the block writes is checked against it before the first
      # slice, see #slice_target. Hashes and Arrays, whose values a contract would convert as they are written, are
      # checked by the workers instead.
      #
      # Raises ArgumentError when this category cannot read the lines, see #slice_target.
      def write_slices(writer, validate_rows: nil, contract: nil, &block)
        # Records written without a format can be any object, such as an Integer or nil, so they are written as they
        # are, to the store of slices itself, see Sliced::Writer::Input#<<.
        return yield(writer) unless tabular?

        detect_format(file_name)
        validate = upload_validates_rows?(validate_rows)
        return typed_target(writer).writer(typed_mode, validate: validate, &block) unless formatted?

        # Raises for an option that v8 removed, or for stale columns, before the block runs, also when it writes nothing.
        check_removed_options
        check_columns_not_set if schema.blank?
        FirstRecordWriter.write(block) do |mode, &rows|
          next typed_target(writer, mode).writer(mode, validate: validate, &rows) unless mode == :line

          target      = slice_target(writer, contract).encoding(cleaner: upload_cleaner)
          replacement = invalid_character_replacement
          target.encoding(replace: replacement) if replacement
          target.writer(:line, validate: validate, &rows)
        end
      end

      # Returns [true|false] whether an upload into this category parses each row of its file as it uploads it: the
      # supplied `validate_rows:` of the upload, unless it is nil, otherwise this category's, see #validate_rows. Always
      # false without a format, which has no rows to parse.
      def upload_validates_rows?(validate_rows = nil)
        tabular? && validate_rows_setting(validate_rows) == true
      end

      # Raises ArgumentError when a file, or the lines that the block of an upload writes, cannot be uploaded into this
      # category with the supplied `validate_rows:` of the upload, see #upload_validates_rows?: when it is not true,
      # false or nil, or when it, or else this category's `validate_rows`, is true without a format, which has no rows
      # to validate, or when this category was saved before Rocket Job v8 with a mode that v8 did not convert, such as
      # :array, see #convert_saved_mode, also without a format. The other options that v8 removed only raise in a
      # format, see Category::Base#check_removed_options, since they had no effect without one. Also when its
      # `slice_size` is nil, 0 or negative, which no slice can be filled by, before anything is uploaded into a job that
      # is not saved yet. Saving the job also rejects a `slice_size` that was not set as an Integer, such as 1.5, which
      # this field reads as 1.
      def check_upload(validate_rows = nil)
        unless [nil, true, false].include?(validate_rows)
          raise(ArgumentError, "Input category #{name}: validate_rows: must be true or false, not #{validate_rows.inspect}")
        end
        unless slice_size.is_a?(Integer) && slice_size.positive?
          raise(ArgumentError,
                "Input category #{name}: slice_size must be an Integer greater than 0, not #{slice_size.inspect}")
        end

        check_removed_options(attributes.slice("mode"))
        return if tabular? || !validate_rows_setting(validate_rows)

        raise(ArgumentError, "Input category #{name}: validate_rows: needs a format, whose rows it validates, such as " \
                             ":auto, which reads a file in the format of its file name")
      end

      # Raises when this category cannot parse the records of the supplied kind of object, such as a range, whose
      # records are `[first_id, last_id]`, rather than the rows of a file, as a worker parses the supplied slice of them,
      # see #parse_records: ArgumentError in a format that reads the header row of a file, such as CSV, and what IOStreams
      # raises when it cannot read them by this category's schema, such as ArgumentError for one whose `fieldsMatch` is
      # not "exact", or `IOStreams::Errors::InvalidHeader` for one of fewer fields. An ArgumentError names this category
      # and the kind of object. Without a schema, IOStreams reads them by the schema that the slice carries, see
      # `IOStreams::Slice#schema`, such as the names of the two ids of a range, and the records must then be rows of this
      # category's format, as IOStreams says when it writes them: not of the :text format, whose rows are each one value,
      # nor of Parquet, which needs a schema. Otherwise every slice would fail once a worker parsed it, or give `#perform`
      # a record that its format cannot hold. The rows of a query are written in the format instead, see #copy_rows.
      #
      # With a contract, see RocketJob::Batch::Contracts, the records are checked by reading them through it, whatever
      # the format of this category, since the slice says how its rows are read.
      def check_record_upload(kind, slice, contract: nil)
        return parse_records(slice, contract: contract) { nil } if contract
        return unless tabular?
        return check_record_lines(slice) if rows_are_lines?(records_format)
        return parse_records(slice) { nil } if schema.present?

        IOStreams.stream(StringIO.new).format(records_format).writer(:hash) do |rows|
          parse_records(slice) { |row| rows << row }
        end
      rescue ArgumentError => e
        raise(ArgumentError, "Input category #{name}: cannot upload #{kind} in the #{format.inspect} format. #{e.message}")
      end

      # Yields to upload a file into this category, see RocketJob::Batch::IO#upload. When the upload raises, its records
      # are not kept, so the fields that it set are restored, see #upload_state, such as the format that :auto was
      # replaced with, and the file can be uploaded again, such as when the job is retried.
      def uploading
        state = upload_state
        yield
      rescue Exception
        restore_upload_state(state)
        raise
      end

      # Returns [Hash] the fields that an upload sets, see #restore_upload_state: the file name, and the format that
      # :auto is replaced with.
      def upload_state
        UPLOAD_FIELDS.to_h { |name| [name, attributes[name]] }
      end

      # Sets the fields that an upload sets to the supplied ones, see #upload_state, so that the category is as it was
      # before the uploads since, whose records were removed.
      def restore_upload_state(state)
        UPLOAD_FIELDS.each { |name| public_send(:"#{name}=", state[name]) }
      end

      # Returns [RocketJob::Category::Input] a copy of this category, with its settings, its file name too, for the next
      # run of its job, see Category::Base#restart_copy, with the format :auto back in place of the format that an
      # upload replaced it with, see #format_detected?, so that the next run reads its own file in the format of its
      # file name, such as JSON after CSV.
      #
      # Parameters:
      #   defined [RocketJob::Category::Input|nil]
      #     The category of this name that the job class defines, which a new job starts with, or nil when it defines
      #     none, see RocketJob::Batch::Categories#rocket_job_restart_copy_to.
      def restart_copy(defined = nil)
        copy        = super()
        copy.format = :auto if format_detected?(defined)
        copy
      end

      private

      # Adds an error when `validate_rows` is true without a format, whose rows it would validate, see #validate_rows.
      def validate_rows_has_format
        errors.add(:validate_rows, "needs a format, whose rows it validates") if validate_rows && !tabular?
      end

      # Reads the `mode` that Rocket Job 7 saved in this category, which v8 removed, see .removed_option_names, as the
      # `validate_rows` that replaces it, once the category is read from the database:
      # :hash
      #   Read as `validate_rows: true` in a format, see #mode_validates_rows?, otherwise dropped.
      # :line
      #   The default, which had no effect, so it is dropped.
      # :array, or any other value
      #   Kept, so that the next run of a scheduled job is still created, and its upload raises, see #check_upload, while
      #   the workers still read the records that Rocket Job 7 uploaded into it, such as the Arrays of its :array mode,
      #   see #check_read_options.
      #
      # The category, and so its job, is changed, as though it had been set: saving the job removes the `mode` from
      # the database, and saves the `validate_rows` that replaces it, so that it is read the same way, also once the
      # format is changed, and can be changed like any other setting.
      def convert_saved_mode
        mode = attributes["mode"]
        return unless CONVERTED_MODES.include?(mode.to_s)

        remove_attribute("mode")
        self.validate_rows = true if mode_validates_rows?(mode, format, validate_rows)
      end

      # Returns [true|false] whether the supplied `mode` that Rocket Job 7 saved, see #convert_saved_mode, is read as
      # `validate_rows: true` in a category with the supplied format and `validate_rows`: :hash in a format, unless
      # `validate_rows` was set too, which then applies, as in Rocket Job 7.2. Without a format it had no effect, as in
      # Rocket Job 7.0, which only parsed a file into Hashes for the `stream_mode: :hash` of `#upload`.
      def mode_validates_rows?(mode, format, validate_rows)
        mode.to_s == "hash" && format.present? && validate_rows.nil?
      end

      # Returns [true|false|nil] the supplied `validate_rows:` of an upload, unless it is nil, otherwise this category's,
      # see #validate_rows, which is nil when neither is set, see #upload_validates_rows?.
      def validate_rows_setting(validate_rows)
        validate_rows.nil? ? self.validate_rows : validate_rows
      end

      # Replaces a format of :auto with the format of the supplied path, which its file name gives, otherwise CSV, so
      # that an upload reads its file, or the lines that its block writes, in it, see #upload_path and #write_slices.
      # A stored url that IOStreams cannot make a path of, which the file name holds as a String, see
      # IOStreams::Path.demongoize, raises what IOStreams raises for it.
      def detect_format(path)
        self.format = auto_format(path) if format == :auto
      end

      # Returns [Symbol] the format that :auto reads the file of the supplied path or file name in: the format that its
      # file name gives, otherwise CSV, see #detect_format.
      def auto_format(path)
        (path && IOStreams.new(path).format) || :csv
      end

      # Returns [true|false] whether an upload replaced this category's format of :auto, which the supplied category
      # that its job class defines has, see #restart_copy, with the format of its file name, see #detect_format, rather
      # than another format being set in its place, such as in Mission Control: when its format is the one that :auto
      # gives for its file name. Not for a file name that IOStreams could not make a path of in this process, which is
      # held as a String, see IOStreams::Path.demongoize, since its format is not known.
      def format_detected?(defined)
        return false if format == :auto || defined&.format != :auto || file_name.is_a?(String)

        format == auto_format(file_name)
      end

      # Returns [true|false] whether the rows of this category's format, or of the supplied format, are lines of text,
      # such as CSV or JSON, which a file, or the block of an upload, gives as they are, see #copy_slices and
      # #write_slices, rather than Ruby objects, such as those of :hash or :array, or rows that are not lines, such as
      # those of Parquet, see IOStreams::Stream#lines_of_text?. An upload asks once it has replaced a format of :auto, see
      # #detect_format, and of the format alone, since the file name of the category can be that of another upload, such
      # as a spreadsheet's. #check_record_upload asks of a format of :auto resolved by the file name, see #records_format,
      # as the workers read the records.
      def rows_are_lines?(format = self.format)
        IOStreams.stream(StringIO.new).format(format).lines_of_text?
      end

      # Returns [true|false] whether IOStreams writes the records of an upload into this category in its format, see
      # #copy_slices: when it has a format whose rows are lines of text. Otherwise the records are held as they are:
      # without a format, see #copy_slices and #write_slices, and in a format whose rows are values, such as :hash,
      # :array or Parquet, see #typed_target.
      def formatted?
        tabular? && rows_are_lines?
      end

      # Returns [IOStreams::Stream] that writes the records of an upload in a format whose rows are values, see
      # #formatted?: Hashes for :hash and Parquet, whose records are typed, as those of a query are, and Arrays for
      # :array, after their header row, see #typed_mode, or as the supplied mode says, by this category's schema, when
      # it has one.
      def typed_target(writer, mode = typed_mode)
        slice_target(writer).format(mode == :array ? :array : :hash)
      end

      # Returns [Symbol] the mode that IOStreams writes the records of an upload in, in a format whose rows are values,
      # see #typed_target.
      def typed_mode
        format == :array ? :array : :hash
      end

      # Returns [IOStreams::Stream] that writes the rows of a query, see #copy_rows and #write_rows: in this category's
      # format when its rows are lines, see #formatted?, otherwise as the typed values of each row, after the names of
      # the columns, in the :array format, which #parse_rows reads.
      def rows_target(writer)
        formatted? ? slice_target(writer) : IOStreams.stream(writer).format(:array)
      end

      # Returns [true|false] whether the rows of the supplied slice are each parsed on their own, see #parse_rows, rather
      # than read by IOStreams by the header row and format that the slice carries: the rows of a slice in the :text
      # format, which have no columns, such as those of a file without a format, or of a `.text` file, unless this
      # category is in the :text format with a schema, and the rows of a slice in a category without a format, such as
      # those of a query or the ranges of a Range. IOStreams reads every other slice by this category's schema, as the
      # slice says: by its header row, by the keys of its records, such as those of the :hash format, or, without either,
      # such as the typed rows of the :array format, or the lines of the :text format, by the fields of the schema in
      # order.
      def rows_parsed_alone?(slice)
        !tabular? || (slice.format == :text && (format != :text || schema.blank?))
      end

      # Yields the record of each row of the supplied slice, see #rows_parsed_alone?, as `#perform` receives it, see
      # #parse, with its line and record number, see #parse_records: in a category without a format, the row of a query
      # of one column, see #rows_target, is its value, as Rocket Job 7 uploaded it.
      def parse_rows(slice)
        value = !tabular? && slice.header&.size == 1
        slice.each { |row, line, number| yield parse(value ? row.first : row), line, number }
      end

      # Returns [IOStreams::Stream] that writes lines to the supplied store of slices, see Sliced::Writer::Input, by this
      # category's schema, when it has one, in its format, which an upload has detected when it was :auto, see
      # #detect_format. With the supplied contract, see RocketJob::Batch::Contracts, IOStreams checks the header row of
      # the lines against it before the first slice, raising IOStreams::Errors::InvalidHeader, while each slice still
      # holds the lines and header row as they are, which the workers read through the contract, see #parse_records.
      #
      # Raises ArgumentError, before any line is read, when this category was saved before Rocket Job v8 with an option
      # that v8 removed, see Category::Base#check_removed_options, or, without a schema, holds columns that no upload
      # read, see #check_columns_not_set.
      def slice_target(writer, contract = nil)
        check_removed_options
        check_columns_not_set if schema.blank?
        IOStreams.stream(writer).schema(schema_descriptor).format(format).as(contract)
      end

      # Raises what IOStreams raises when the supplied file cannot be read through the supplied contract, by this
      # category's schema, see IOStreams::Stream#validate_contract!, such as IOStreams::Errors::InvalidHeader for a
      # column that the contract requires and the file does not have, or IOStreams::Errors::IncompatibleType for a
      # column whose declared type, such as of Parquet, can never be that of its field. It reads only the start of the
      # file.
      def check_contract(path, contract)
        check_removed_options
        path.dup.schema(schema_descriptor).as(contract).validate_contract!
      end

      # Raises ArgumentError when this category was saved before Rocket Job v8 with an option that v8 removed that
      # changes how its records are read, see Category::Base#check_removed_options: every one but `mode`, since the
      # records that Rocket Job 7 uploaded in its :array mode are read as any other, such as by a job that was running
      # when its servers were upgraded, while an upload raises for it, see #check_upload.
      #
      # Checked once for each instance of the category, rather than for each slice that a worker processes, since the
      # options that a saved category holds do not change.
      def check_read_options
        return if @read_options_checked

        check_removed_options(attributes.except(*self.class.fields.keys, "mode"))
        @read_options_checked = true
      end

      # The text that replaces each character that is not valid in the file's encoding, see #invalid_characters.
      INVALID_CHARACTER_REPLACEMENTS = {remove: "", replace: "�"}.freeze
      private_constant :INVALID_CHARACTER_REPLACEMENTS

      # Raises ArgumentError when the supplied path has a schema other than this category's, which the workers read each
      # slice of the file with, see #parse_records, also when this category has none.
      def check_path_schema(path)
        return if path.schema.nil? || path.schema == schema

        raise(ArgumentError, "Set the schema of the file uploaded into input category #{name} on the category, not on " \
                             "the path, since its workers read each slice with the category's schema")
      end

      # Sets what the path does with each character that is not valid in the file's encoding, see
      # #invalid_characters, unless the caller set `replace:` on the path.
      def apply_invalid_characters(path)
        return if path.setting(:encode)&.key?(:replace)

        replacement = invalid_character_replacement
        path.encoding(replace: replacement) if replacement
      end

      # Returns [String|nil] the text that replaces each character of an upload that is not valid in its encoding, see
      # #invalid_characters, or nil when such a character raises.
      def invalid_character_replacement
        handling = invalid_characters || (tabular? && format != :fixed ? :remove : :raise)
        INVALID_CHARACTER_REPLACEMENTS[handling]
      end

      # Returns [Symbol|Proc] how an upload in this category's tabular format cleans the text of a file, see
      # #upload_path, and the lines that the block of an upload writes, see #write_slices: each non-printable character
      # other than a line ending, such as NUL padding or a tab, is replaced with a space in a fixed width format, so
      # that the columns stay in place, and removed in any other tabular format.
      def upload_cleaner
        format == :fixed ? FIXED_WIDTH_CLEANER : :printable
      end

      # Yields nil for each blank record of the supplied records, see #parse_saved_records, and each other record as
      # IOStreams reads it, see #saved_records_stream, with each run of them between blank records numbered from the
      # number of its first record, the supplied record number being that of the first of the records.
      def parse_record_runs(records, number)
        records.chunk_while { |record, other| record.blank? == other.blank? }.each do |run|
          if run.first.blank?
            run.each { yield(nil, nil, nil) }
          else
            saved_records_stream(run, number).each(:hash) { |record| yield(record, nil, nil) }
          end
          number += run.size
        end
      end

      # Returns [IOStreams::Stream] that reads the supplied records, see #parse_saved_records, as one IOStreams::Slice, as
      # #parse_records reads the slices of a file. The kind of the first record that is not nil says how they are read:
      # - A Hash, such as one that Rocket Job 7 parsed in its :hash mode, by the keys of the columns, see #columns, which
      #   IOStreams matches to the keys of the Hash, narrowing it to them, or without columns, as it is.
      # - An Array, such as one that Rocket Job 7 read in its :array mode, by the columns, without the values of their
      #   blank columns, see #saved_records_slice, or by this category's schema, its values in their order.
      # - A line of a file, in this category's format, by the columns as its header row, see #columns, and this
      #   category's schema, see #schema, as the slices of a file are read.
      def saved_records_stream(records, record_number)
        stream = IOStreams.stream(saved_records_slice(records, record_number))
        case records.first
        when Hash
          columns.present? ? stream.schema(columns_schema.merge("fieldsMatch" => "partial")) : stream
        when Array
          stream.schema(schema.present? ? schema_descriptor : columns_schema)
        else
          stream.schema(schema_descriptor)
        end
      end

      # Returns [IOStreams::Slice] the supplied records, see #saved_records_stream, numbered from the supplied record
      # number, in the :hash format for Hashes, which keeps a Hash whose values are all blank, as Rocket Job 7 did, the
      # :array format for Arrays, otherwise in this category's format, see #records_format, after the columns as their
      # header row. Without a schema, an Array is read by the columns, so the value of each blank column is left out of
      # it, see #without_blank_columns, as the blank column is left out of the schema of the columns, see #columns_schema,
      # and as Rocket Job 7 left it out of the record, so that every other value stays in the column of its field.
      def saved_records_slice(records, record_number)
        case records.first
        when Hash
          IOStreams::Slice.new(records, format: :hash, blank_rows: false, record_number: record_number)
        when Array
          records = without_blank_columns(records) if schema.blank?
          IOStreams::Slice.new(records, format: :array, record_number: record_number)
        else
          IOStreams::Slice.new(records, header: columns.presence, format: records_format, record_number: record_number)
        end
      end

      # Raises when this category, in a format whose rows are lines, see #rows_are_lines?, which is its format, or that
      # of its file name when it is :auto, see #records_format, cannot hold the supplied records,
      # see #check_record_upload: IOStreams writes them, by this category's schema, into a slice in its format, as it
      # writes the lines of an upload, which raises ArgumentError when the format reads the header row of a file, such as
      # CSV, since the slice then carries one.
      def check_record_lines(slice)
        store = Sliced::SliceHolder.new
        IOStreams.stream(store).schema(schema_descriptor).format(records_format).writer(:hash) do |rows|
          parse_records(slice) { |row| rows << row }
        end
        return unless store.slice&.header?

        raise(ArgumentError, "It reads the header row of a file. Upload it into a category without a format")
      end

      # Returns [Hash] a schema whose fields are the columns, see #columns, without types, or nil without columns. A
      # blank column, of a header row in which a column had no name, or one that was cleansed away, such as `#`, is left
      # out, as Rocket Job 7 left its values out of each record.
      def columns_schema
        {"fields" => columns.reject(&:blank?).map { |column| {"name" => column} }} if columns.present?
      end

      # Returns [Array] the supplied records, see #saved_records_slice, with the value of each blank column, see
      # #columns_schema, left out of each Array, so that a value after it, or more values than the columns, stay in
      # their place.
      def without_blank_columns(records)
        blank = columns.to_a.each_index.select { |index| columns[index].blank? }
        return records if blank.empty?

        records.map { |record| record.is_a?(Array) ? record.reject.with_index { |_, index| blank.include?(index) } : record }
      end

      # Returns [Symbol] the format of the records of this category: its format, or when it is :auto, that of its file
      # name, otherwise CSV, as an upload detects it, see #detect_format.
      def records_format
        format == :auto ? auto_format(file_name) : format
      end

      # Raises ArgumentError when the columns are not the header row of a file that Rocket Job 7 uploaded, see #columns:
      # when IOStreams, which cleanses a header row in a format that has one, as Rocket Job 7 cleansed it when the file was
      # uploaded, reads them as other names, since Rocket Job v8 cannot read the lines by them as Rocket Job 7 did:
      # columns that were not cleansed, which an application set before v8 for a file without a header row, see
      # .removed_option_names. A blank column, which Rocket Job 7 cleansed to "", is not compared, since IOStreams leaves
      # it out of the header row, as Rocket Job 7 left its values out of each record, see #columns_schema.
      #
      # Checked once for the columns and format, rather than for each slice.
      def check_header_row
        checked = [columns.dup, records_format]
        return if @header_row_checked == checked

        header = IOStreams::Slice.new(header: columns, format: records_format)
        fields = IOStreams.stream(header).infer_schema.to_h[:fields]
        if fields.map { |field| field[:name] } == columns.reject(&:blank?)
          @header_row_checked = checked
          return
        end

        raise(ArgumentError,
              "Input category #{name} holds columns that are not the header row of an uploaded file, so they are the " \
              "columns of a file without a header row: #{self.class.removed_options_message(%w[columns])}")
      end

      # Raises ArgumentError when the category holds columns, see #columns, before an upload into it without a schema
      # reads its file, which would read the first row of a file without a header row as its header row: the columns
      # of a scheduled job saved by Rocket Job 7, which copied the header row of an upload into its next run, or columns
      # set for a file without a header row, which Rocket Job v8 removed.
      def check_columns_not_set
        return if columns.blank?

        raise(ArgumentError,
              "Input category #{name} holds columns, which Rocket Job v8 never sets, so a file cannot be uploaded " \
              "into it without a schema. When Rocket Job 7 uploaded a file into this category of a job that is " \
              "still running, upload the next file into a new job, since this one reads its lines by those columns. " \
              "When Rocket Job 7 copied them from an earlier run of a scheduled job, clear them. Otherwise they are " \
              "the columns of a file without a header row: #{self.class.removed_options_message(%w[columns])}")
      end
    end
  end
end

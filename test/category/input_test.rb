require_relative "../test_helper"

module Batch
  class CategoryTest < Minitest::Test
    # Records the deprecation warnings of this thread, and drops its other warnings, while #deprecation_warnings runs.
    # Prepended to Warning rather than stubbing Warning.warn: when Semantic Logger has prepended its own #warn to
    # Warning (with json 2.8 to 3.0), a stub, once removed, leaves an alias of it on Warning whose `super` calls
    # itself, so that every later warning overflows the stack.
    module DeprecationRecorder
      def warn(message, *, category: nil, **)
        warnings = Thread.current[:rocket_job_test_deprecations]
        return super unless warnings

        warnings << message if category == :deprecated
        nil
      end
    end
    Warning.singleton_class.prepend(DeprecationRecorder)

    # A job whose main input category reads each file in the format of its file name.
    class AutoFormatJob < RocketJob::Job
      include RocketJob::Batch

      self.destroy_on_complete = false

      input_category format: :auto
      output_category

      def perform(record)
        record
      end
    end

    describe RocketJob::Category::Input do
      let(:mode_message) do
        "mode: was removed in Rocket Job v8: use validate_rows: true in place of mode: :hash, which parses each row " \
          "of a file in the category's format when it is uploaded, and remove mode: :array, since the workers parse " \
          "the lines of a file in the category's format, see " \
          "https://rocketjob.reidmorrison.com/upgrading.html#replace-the-hash-mode-with-validate_rows"
      end

      describe "the column options, which v8 removed" do
        let(:removed_message) do
          "were removed in Rocket Job v8, describe the columns of the file with the category's schema instead, see " \
            "#{RocketJob::Category::Base::REMOVED_OPTIONS_GUIDE}"
        end

        def saved_category(attributes)
          Mongoid::Factory.from_db(RocketJob::Category::Input, {"name" => "main", "format" => "csv"}.merge(attributes))
        end

        it "are not fields" do
          category = RocketJob::Category::Input.new

          %i[allowed_columns required_columns skip_unknown header_cleanser cleanse_header!].each do |name|
            refute_respond_to category, name
          end
        end

        it "are named when they are set to a value that had an effect" do
          properties = {
            allowed_columns:  %w[name],
            required_columns: %w[name],
            skip_unknown:     true,
            header_cleanser:  :none,
            columns:          %w[name]
          }

          assert_equal %w[allowed_columns required_columns skip_unknown header_cleanser columns],
                       RocketJob::Category::Input.removed_options(properties)
          assert_equal %w[skip_unknown header_cleanser],
                       RocketJob::Category::Input.removed_options("skip_unknown" => "true", "header_cleanser" => "none")
        end

        it "are left out when they are set to their defaults, which had no effect, as Mission Control saves them" do
          properties = {
            "allowed_columns" => [],
            "skip_unknown"    => "false",
            "header_cleanser" => "default",
            "columns"         => nil,
            "slice_size"      => 10
          }

          assert_empty RocketJob::Category::Input.removed_options(properties)
          assert_equal({"columns" => nil, "slice_size" => 10}, RocketJob::Category::Input.supported_properties(properties))
          assert_empty RocketJob::Category::Input.new.property_errors(properties)
        end

        it "raise when an input category is defined with them" do
          error = assert_raises(ArgumentError) do
            Class.new(RocketJob::Job) do
              include RocketJob::Batch

              input_category format: :csv, allowed_columns: %w[name zip], skip_unknown: true
            end
          end

          assert_equal "allowed_columns, skip_unknown #{removed_message}", error.message
        end

        it "do not raise when an input category is defined with their defaults" do
          job_class = Class.new(RocketJob::Job) do
            include RocketJob::Batch

            input_category format: :csv, skip_unknown: false, header_cleanser: :default
          end

          assert_equal :csv, job_class.new.input_category.format
        end

        it "are reported as an error of the properties of a Dirmon entry or an UploadFileJob" do
          category = RocketJob::Category::Input.new(format: :csv)

          assert_equal ["required_columns, header_cleanser #{removed_message}"],
                       category.property_errors("required_columns" => %w[name], "header_cleanser" => "none")
          assert_equal ["columns was removed in Rocket Job v8, describe the columns of the file with the category's " \
                        "schema instead, see #{RocketJob::Category::Base::REMOVED_OPTIONS_GUIDE}"],
                       category.property_errors("columns" => %w[name zip])
        end

        it "raise when merged into a category" do
          error = assert_raises(ArgumentError) do
            RocketJob::Category::Input.new.merge_properties("allowed_columns" => %w[name], "slice_size" => 10)
          end

          assert_match(/\Aallowed_columns was removed in Rocket Job v8/, error.message)
        end

        it "raise when a category saved with one reads its records, rather than reading them without it" do
          category = saved_category("columns" => %w[name zip], "allowed_columns" => %w[name], "skip_unknown" => true)

          error = assert_raises(ArgumentError) { category.parse("Jack,12345") }
          assert_equal "Input category main: allowed_columns, skip_unknown #{removed_message}", error.message
        end

        it "are ignored in a category saved with their defaults, as Rocket Job 7 saved every category" do
          category = saved_category(
            "columns"         => %w[name zip],
            "skip_unknown"    => false,
            "header_cleanser" => "default"
          )

          assert_equal({"name" => "Jack", "zip" => "12345"}, category.parse("Jack,12345"))
        end
      end

      describe "#slice_size" do
        it "must be an Integer greater than 0, since every upload into the category fills slices of that many records" do
          assert_predicate RocketJob::Category::Input.new(slice_size: 1), :valid?

          {0 => "must be greater than 0", -10 => "must be greater than 0", nil => "can't be blank"}.each_pair do |size, error|
            category = RocketJob::Category::Input.new(slice_size: size)

            refute_predicate category, :valid?
            assert_equal ["Slice size #{error}"], category.errors.full_messages
          end
        end

        it "is reported in the properties of a Dirmon entry or an UploadFileJob" do
          assert_equal ["Slice size must be greater than 0"], RocketJob::Category::Input.new.property_errors("slice_size" => 0)
          assert_equal ["Slice size must be an integer"], RocketJob::Category::Input.new.property_errors("slice_size" => 1.5)
        end

        it "raises before anything is uploaded into a job that is not saved yet" do
          [0, -10, nil].each do |size|
            job = AutoFormatJob.new
            job.input_category.slice_size = size

            error = assert_raises(ArgumentError) { job.upload(StringIO.new("name\nJack\n"), file_name: "people.csv") }
            assert_equal "Input category main: slice_size must be an Integer greater than 0, not #{size.inspect}", error.message
            assert_equal 0, job.input.count
          end
        end
      end

      describe "#validate_rows" do
        it "is false by default" do
          refute RocketJob::Category::Input.new.validate_rows
        end

        it "needs a format, whose rows it validates" do
          assert_predicate RocketJob::Category::Input.new(format: :csv, validate_rows: true), :valid?
          assert_predicate RocketJob::Category::Input.new(format: :auto, validate_rows: true), :valid?

          category = RocketJob::Category::Input.new(validate_rows: true)

          refute_predicate category, :valid?
          assert_equal ["Validate rows needs a format, whose rows it validates"], category.errors.full_messages
        end

        it "is reported in the properties of a Dirmon entry or an UploadFileJob without a format" do
          category = RocketJob::Category::Input.new

          assert_equal ["Validate rows needs a format, whose rows it validates"],
                       category.property_errors("validate_rows" => true)
          assert_empty category.property_errors("format" => "csv", "validate_rows" => true)
        end
      end

      describe "#upload_validates_rows?" do
        it "is the validate_rows of the category" do
          refute_predicate RocketJob::Category::Input.new(format: :csv), :upload_validates_rows?
          assert_predicate RocketJob::Category::Input.new(format: :csv, validate_rows: true), :upload_validates_rows?
        end

        it "is the validate_rows of the upload, unless it is nil" do
          category = RocketJob::Category::Input.new(format: :csv, validate_rows: true)

          refute category.upload_validates_rows?(false)
          assert category.upload_validates_rows?(nil)

          category.validate_rows = false

          assert category.upload_validates_rows?(true)
          assert RocketJob::Category::Input.new(format: :csv).upload_validates_rows?(true)
        end

        it "is false without a format, which has no rows to validate" do
          refute RocketJob::Category::Input.new.upload_validates_rows?(true)
        end
      end

      describe "a category that Rocket Job 7 saved with a mode" do
        def saved(attributes)
          Mongoid::Factory.from_db(RocketJob::Category::Input, {"name" => "main"}.merge(attributes))
        end

        it "reads the :hash mode as validate_rows: true in a format, which validate_rows replaces" do
          category = saved("format" => "csv", "mode" => "hash")

          assert category.validate_rows
          assert_predicate category, :upload_validates_rows?
          refute category.attributes.key?("mode")
          # Changed, so that saving its job saves the conversion.
          assert_equal %w[mode validate_rows], (category.changed & %w[mode validate_rows]).sort
          assert_predicate category, :valid?
        end

        it "keeps the validate_rows that was saved with it" do
          category = saved("format" => "csv", "mode" => "hash", "validate_rows" => false)

          # Not refute, which also passes for nil.
          assert_same false, category.validate_rows
          refute_predicate category, :upload_validates_rows?
          refute_includes category.changed, "validate_rows"
        end

        it "drops the :hash mode without a format, and the :line mode, which had no effect" do
          [saved("mode" => "hash"), saved("format" => "csv", "mode" => "line")].each do |category|
            assert_nil category.validate_rows
            refute category.attributes.key?("mode")
            assert_includes category.changed, "mode"
            assert_predicate category, :valid?
          end
        end

        it "keeps a mode that Rocket Job 7 did not accept either, which raises when it is uploaded into" do
          category = saved("format" => "csv", "mode" => "Hash")

          assert_nil category.validate_rows
          assert_equal "Hash", category.attributes["mode"]
          error = assert_raises(ArgumentError) { category.check_upload }
          assert_equal "Input category main: #{mode_message}", error.message
        end

        it "keeps the :array mode, so that its next run can still be created, and raises when it is uploaded into" do
          category = saved("mode" => "array")

          assert_predicate category, :valid?
          assert_predicate category.restart_copy, :valid?
          error = assert_raises(ArgumentError) { category.check_upload }
          assert_equal "Input category main: #{mode_message}", error.message
        end

        it "reads the records of a category saved with the :array mode, since only an upload raises for it" do
          category = saved("format" => "csv", "mode" => "array")
          rows     = IOStreams::Slice.new(["Jack,21"], header: %w[name age], format: :csv, record_number: 1)
          records  = []
          category.parse_records(rows) { |record| records << record }

          assert_equal [{"name" => "Jack", "age" => "21"}], records
        end

        it "still raises when it reads the records of a category saved with another option that v8 removed" do
          category = saved("format" => "csv", "mode" => "array", "skip_unknown" => true)
          rows     = IOStreams::Slice.new(["Jack,21"], header: %w[name age], format: :csv, record_number: 1)

          error = assert_raises(ArgumentError) { category.parse_records(rows) { nil } }
          assert_match(/\AInput category main: skip_unknown was removed in Rocket Job v8/, error.message)
        end
      end

      describe "#restart_copy" do
        after do
          AutoFormatJob.all.each(&:cleanup!)
          AutoFormatJob.delete_all
        end

        it "reads the file of the next run of its job in the format of its file name, when its job class defines :auto" do
          job = AutoFormatJob.new
          job.upload(StringIO.new("name\nJack\n"), file_name: "people.csv")

          assert_equal :csv, job.input_category.format
          job.save!
          job.create_restart!
          restarted = AutoFormatJob.where(:id.ne => job.id).first

          assert_equal :auto, restarted.input_category.format
          assert_equal "people.csv", restarted.input_category.file_name.to_s
          assert_equal 1, restarted.upload(StringIO.new(%({"name":"Jill"}\n)), file_name: "people.json")
          restarted.perform_now

          assert_equal [{"name" => "Jill"}], restarted.output.first.to_a
        end

        it "keeps a format that was set in place of :auto, rather than the format of its file name" do
          job = AutoFormatJob.new
          job.input_category.format    = :psv
          job.input_category.file_name = "people.csv"

          assert_equal :psv, job.input_category.restart_copy(AutoFormatJob.new.input_category).format
        end

        it "keeps a format that its job class defines in place of :auto" do
          job = AutoFormatJob.new
          job.input_category.format    = :csv
          job.input_category.file_name = "people.csv"
          defined                      = RocketJob::Category::Input.new(format: :csv)

          assert_equal :csv, job.input_category.restart_copy(defined).format
        end
      end

      describe "mode in the properties of a category" do
        it "raises for the :hash and :array modes when an input category is defined with one" do
          %i[hash array].each do |mode|
            error = assert_raises(ArgumentError) do
              Class.new(RocketJob::Job) do
                include RocketJob::Batch

                input_category format: :csv, mode: mode
              end
            end

            assert_equal mode_message, error.message
          end
        end

        it "reports the :hash and :array modes in the properties of a Dirmon entry or an UploadFileJob" do
          category = RocketJob::Category::Input.new

          assert_equal [mode_message], category.property_errors("mode" => "array")
          assert_equal [mode_message], category.property_errors("mode" => :hash)
          assert_equal ["allowed_columns was removed in Rocket Job v8, describe the columns of the file with the " \
                        "category's schema instead, see #{RocketJob::Category::Base::REMOVED_OPTIONS_GUIDE}. " \
                        "#{mode_message}"],
                       category.property_errors("mode" => "hash", "allowed_columns" => %w[name])
          assert_raises(ArgumentError) { category.merge_properties("mode" => "hash") }
        end

        it "drops the :line mode, which had no effect" do
          assert_equal({"format" => "csv"}, RocketJob::Category::Input.supported_properties("format" => "csv", "mode" => "line"))
          assert_empty RocketJob::Category::Input.new.property_errors("mode" => "line")
        end

        it "raises for a mode that Rocket Job 7 did not accept either" do
          assert_equal [mode_message], RocketJob::Category::Input.new.property_errors("mode" => :hashes)
          assert_raises(ArgumentError) { RocketJob::Category::Input.supported_properties("mode" => "Hash") }
        end
      end

      describe "#convert_saved_properties" do
        let(:csv_category) { RocketJob::Category::Input.new(format: :csv) }

        it "replaces the :hash mode with validate_rows: true in the format of the category" do
          assert_equal({"name" => "main", "validate_rows" => true},
                       csv_category.convert_saved_properties("name" => "main", "mode" => "hash"))
        end

        it "replaces the :hash mode with validate_rows: true in the format of the properties" do
          assert_equal({"format" => :json, "validate_rows" => true},
                       RocketJob::Category::Input.new.convert_saved_properties(format: :json, mode: :hash))
        end

        it "drops the :hash mode without a format, and the :line mode, which had no effect" do
          assert_equal({"slice_size" => 10}, RocketJob::Category::Input.new.convert_saved_properties("slice_size" => 10, "mode" => "hash"))
          assert_equal({"format" => nil}, csv_category.convert_saved_properties("format" => nil, "mode" => "hash"))
          assert_equal({}, csv_category.convert_saved_properties("mode" => "line"))
        end

        it "keeps the validate_rows of the properties, otherwise of the category" do
          assert_equal({"validate_rows" => false},
                       csv_category.convert_saved_properties("mode" => "hash", "validate_rows" => false))

          csv_category.validate_rows = false

          assert_equal({}, csv_category.convert_saved_properties("mode" => "hash"))
        end

        it "keeps any other mode, which is reported as not valid" do
          properties = {"mode" => "array"}

          assert_same properties, csv_category.convert_saved_properties(properties)
          assert_equal [mode_message], csv_category.property_errors(properties)
        end

        it "keeps properties without a mode as they are" do
          properties = {encoding: "Windows-1252"}

          assert_same properties, csv_category.convert_saved_properties(properties)
        end
      end

      describe "#check_upload" do
        it "accepts the validate_rows of an upload into a category with a format" do
          category = RocketJob::Category::Input.new(format: :csv)

          [nil, true, false].each do |validate_rows|
            assert_nil category.check_upload(validate_rows)
          end
        end

        it "raises for a validate_rows that is not true or false" do
          error = assert_raises(ArgumentError) { RocketJob::Category::Input.new(format: :csv).check_upload("yes") }
          assert_equal "Input category main: validate_rows: must be true or false, not \"yes\"", error.message
        end

        it "raises for validate_rows: true without a format, whose rows it would validate" do
          category = RocketJob::Category::Input.new

          assert_nil category.check_upload(false)
          error = assert_raises(ArgumentError) { category.check_upload(true) }
          assert_equal "Input category main: validate_rows: needs a format, whose rows it validates, such as :auto, " \
                       "which reads a file in the format of its file name", error.message
        end

        it "raises for the validate_rows of a category without a format, unless the upload supplies false" do
          category = RocketJob::Category::Input.new(validate_rows: true)

          assert_raises(ArgumentError) { category.check_upload }
          assert_nil category.check_upload(false)
        end
      end

      describe "#check_record_upload" do
        let(:schema) { {"fields" => [{"name" => "first_id", "type" => "integer"}, {"name" => "last_id", "type" => "integer"}]} }
        let(:ranges) { RocketJob::Sliced::Input.new(collection_name: "rocket_job.inputs.check_record_upload").range_slice }

        # Returns [ArgumentError] that the category of the supplied properties raises for the upload of a range.
        def range_error(**properties)
          assert_raises(ArgumentError) { RocketJob::Category::Input.new(**properties).check_record_upload("a Range", ranges) }
        end

        it "accepts a range into a category without a format" do
          RocketJob::Category::Input.new.check_record_upload("a Range", ranges)
        end

        it "accepts a range in a format without a header row, whose schema names its values in order" do
          [{format: :json, schema: schema}, {format: :hash, schema: schema},
           {format: :csv, schema: schema.merge("header" => false)}].each do |properties|
            RocketJob::Category::Input.new(**properties).check_record_upload("a Range", ranges)
          end
        end

        it "raises for a range in the :auto format, which reads the format of its file name, otherwise CSV" do
          assert_equal "Input category main: cannot upload a Range in the :auto format. It reads the header row of a " \
                       "file. Upload it into a category without a format", range_error(format: :auto).message
        end

        it "raises for a range in a format that reads the header row of a file" do
          assert_equal "Input category main: cannot upload a Range in the :csv format. It reads the header row of a " \
                       "file. Upload it into a category without a format", range_error(format: :csv, schema: schema).message
        end

        it "accepts a range in a format without a header row and without a schema, whose slices name its values" do
          [{format: :json}, {format: :hash}].each do |properties|
            category = RocketJob::Category::Input.new(**properties)
            category.check_record_upload("a Range", ranges)
            records = []
            category.parse_records(ranges) { |record| records << record }

            assert_equal [{"first_id" => 1, "last_id" => 1}], records
          end
        end

        it "raises for a range in a format without a schema whose rows cannot be its Hash, as IOStreams says" do
          text = range_error(format: :text).message

          assert text.start_with?("Input category main: cannot upload a Range in the :text format. The :text rows " \
                                  "have no header row, and no keys"), text
          parquet = range_error(format: :parquet).message

          assert parquet.start_with?("Input category main: cannot upload a Range in the :parquet format. Writing " \
                                     "Parquet needs a schema"), parquet
        end

        it "raises what IOStreams raises for a range that it cannot read by the schema" do
          message = range_error(format: :json, schema: schema.merge("fieldsMatch" => "subset")).message

          assert message.start_with?("Input category main: cannot upload a Range in the :json format. "), message
        end
      end

      describe "#parse" do
        def deprecation_warnings
          warnings = []
          Thread.current[:rocket_job_test_deprecations] = warnings
          yield
          warnings
        ensure
          Thread.current[:rocket_job_test_deprecations] = nil
        end

        it "reads the header row that an upload stored without a deprecation warning" do
          category = RocketJob::Category::Input.new(format: :csv, columns: %w[first_name zip_code])
          record   = nil
          warnings = deprecation_warnings { record = category.parse("Jack,12345") }

          assert_equal({"first_name" => "Jack", "zip_code" => "12345"}, record)
          assert_empty warnings
        end

        it "reads the header row that Rocket Job 7 uploaded, which did not record that an upload read it" do
          category = Mongoid::Factory.from_db(
            RocketJob::Category::Input,
            {"name" => "main", "format" => "csv", "columns" => %w[first_name zip_code]}
          )

          assert_equal({"first_name" => "Jack", "zip_code" => "12345"}, category.parse("Jack,12345"))
        end

        it "reads the keys of the first JSON record that Rocket Job 7 read as the header row in the :array mode" do
          category = RocketJob::Category::Input.new(format: :json, columns: ["First Name", "zip"])

          assert_equal({"First Name" => "Jack", "zip" => "12345"}, category.parse(%w[Jack 12345]))
        end

        it "leaves out each blank column of the header row that Rocket Job 7 uploaded, and its values, as v7 did" do
          category = Mongoid::Factory.from_db(
            RocketJob::Category::Input,
            {"name" => "main", "format" => "csv", "columns" => ["name", "", "age", ""]}
          )

          # A line, an Array that v7 read in its :array mode, and a Hash that v7 parsed in its :hash mode.
          assert_equal({"name" => "Jack", "age" => "21"}, category.parse("Jack,x,21,"))
          assert_equal({"name" => "Jack", "age" => "21"}, category.parse(["Jack", "x", "21", nil]))
          assert_equal({"name" => "Jack", "age" => "21"}, category.parse({"name" => "Jack", "age" => "21"}))
          assert_raises(IOStreams::Errors::InvalidHeader) { category.parse(["Jack", "x", "21", nil, "more"]) }
        end

        it "raises for columns that are not a header row, which were set for a file without one before v8" do
          category = RocketJob::Category::Input.new(format: :csv, columns: %w[Name Zip])

          error = assert_raises(ArgumentError) { category.parse("Jack,12345") }
          assert_equal "Input category main holds columns that are not the header row of an uploaded file, so they " \
                       "are the columns of a file without a header row: columns was removed in Rocket Job v8, describe " \
                       "the columns of the file with the category's schema instead, see " \
                       "#{RocketJob::Category::Base::REMOVED_OPTIONS_GUIDE}", error.message
        end

        it "checks the columns again once they are changed in place" do
          category = RocketJob::Category::Input.new(format: :csv, columns: %w[name])
          category.parse("Jack")
          category.columns << "Zip Code"

          assert_raises(ArgumentError) { category.parse("Jack,12345") }
        end

        it "reads by the columns that are set when it is asked" do
          category = RocketJob::Category::Input.new(format: :csv, columns: %w[name zip])

          assert_equal({"name" => "Jack", "zip" => "12345"}, category.parse("Jack,12345"))
          category.columns = %w[first_name zip_code]

          assert_equal({"first_name" => "Jack", "zip_code" => "12345"}, category.parse("Jack,12345"))
        end

        it "narrows a Hash that Rocket Job 7 parsed in its :hash mode to the columns, which IOStreams matches" do
          category = RocketJob::Category::Input.new(format: :csv, columns: %w[first_name zip])

          assert_equal({"first_name" => "Jack", "zip" => "12345"}, category.parse({"First Name" => "Jack", "zip" => "12345", "x" => 1}))
          assert_nil category.parse({})
        end

        it "keeps a Hash whose values are all blank, as Rocket Job 7 parsed it" do
          category = RocketJob::Category::Input.new(format: :csv, columns: %w[a b])

          assert_equal({"a" => nil, "b" => nil}, category.parse({"a" => nil, "b" => ""}).transform_values(&:presence))
        end

        it "raises for a Hash that holds none of the columns" do
          category = RocketJob::Category::Input.new(format: :csv, columns: %w[a b])

          assert_raises(IOStreams::Errors::InvalidHeader) { category.parse({"z" => 1}) }
        end

        it "is nil for a blank record, whatever the format and columns" do
          category = RocketJob::Category::Input.new(format: :csv)

          assert_nil category.parse(nil)
          assert_nil category.parse("")
          assert_nil category.parse({})
        end

        it "reads the records between blank records, in order" do
          category = RocketJob::Category::Input.new(format: :csv, columns: %w[a b])
          records  = []
          category.parse_records(["1,2", nil, "", "3,4"]) { |record| records << record }

          assert_equal [{"a" => "1", "b" => "2"}, nil, nil, {"a" => "3", "b" => "4"}], records
        end

        it "names the record number in the slice of a record that it cannot parse" do
          category = RocketJob::Category::Input.new(format: :json)
          error    = assert_raises(JSON::ParserError) do
            category.parse_records(['{"a":1}', "", "bad"], record_number: 50) { nil }
          end
          assert_includes error.message, "in record 52"
        end

        it "keeps a Hash as it is in a category with a schema, since it was parsed when it was uploaded" do
          category = RocketJob::Category::Input.new(format: :csv, schema: {"fields" => [{"name" => "name"}]})
          record   = {"name" => "Jack", "age" => "21"}

          assert_same record, category.parse(record)
        end

        it "raises for a line of a format with a header row, without columns or a schema to name its values" do
          error = assert_raises(ArgumentError) { RocketJob::Category::Input.new(format: :csv).parse("Jack,12345") }
          assert_includes error.message, "The :csv rows have no header row"
        end

        it "raises for the records of a slice of more than one kind, rather than read them in another format" do
          category = RocketJob::Category::Input.new(format: :csv, columns: %w[name zip])
          error    = assert_raises(ArgumentError) { category.parse_records(["Jack,12345", {"name" => "Jill"}]) { nil } }
          assert_includes error.message, "Hash"
        end

        it "reads a line of a fixed width file by the schema, by the types of its fields" do
          schema = {
            "fields" => [{"name" => "action", "width" => 1}, {"name" => "date", "type" => "date", "width" => 10}],
            "width"  => "remainder"
          }
          category = RocketJob::Category::Input.new(format: :fixed, schema: schema)

          assert_equal({"action" => "A", "date" => Date.new(2026, 10, 13)}, category.parse("A2026-10-13rest"))
        end

        it "reads a record without a header row by the schema, such as a line of JSON" do
          schema   = {"fields" => [{"name" => "first_name"}, {"name" => "age", "type" => "integer"}]}
          category = RocketJob::Category::Input.new(format: :json, schema: schema)

          assert_equal({"first_name" => "Jack", "age" => 21}, category.parse(%({"first_name":"Jack","age":"21"})))
        end

        it "reads a record in the format of the file name when the format is :auto" do
          category = RocketJob::Category::Input.new(format: :auto, file_name: "sample.json")

          assert_equal({"first_name" => "Jack"}, category.parse(%({"first_name":"Jack"})))
        end
      end

      describe "#formatted?" do
        it "is true for a format whose rows are lines of text" do
          assert RocketJob::Category::Input.new(format: :csv).send(:formatted?)
          assert RocketJob::Category::Input.new(format: :json).send(:formatted?)
        end

        it "is false for a format whose rows are values" do
          refute RocketJob::Category::Input.new(format: :hash).send(:formatted?)
          refute RocketJob::Category::Input.new(format: :array).send(:formatted?)
          refute RocketJob::Category::Input.new(format: :parquet).send(:formatted?)
        end

        it "is false without a format" do
          refute RocketJob::Category::Input.new.send(:formatted?)
        end

        it "answers for the format alone, rather than the file name of another upload" do
          refute RocketJob::Category::Input.new(format: :hash, file_name: "people.xlsx").send(:formatted?)
          assert RocketJob::Category::Input.new(format: :json, file_name: "people.xlsx").send(:formatted?)
        end
      end

      describe "#upload_path" do
        it "reads the text of a file in the category's encoding, cleaned, replacing each character that is not valid" do
          category = RocketJob::Category::Input.new(format: :auto, encoding: "Windows-1252", invalid_characters: :replace)

          assert_equal({encoding: "Windows-1252:UTF-8", cleaner: :printable, replace: "�"},
                       category.upload_path("people.csv.gz").setting(:encode))
        end

        it "sets no encoding on the path of a Parquet file, whose rows are not text" do
          category = RocketJob::Category::Input.new(format: :auto, encoding: "Windows-1252", invalid_characters: :replace)
          path     = category.upload_path("people.parquet")

          assert_equal :parquet, category.format
          assert_nil path.setting(:encode), "IOStreams raises for an encoding of the rows of Parquet, which are not text"
        end

        it "sets no encoding on the path of a spreadsheet, whose CSV text IOStreams makes of its cells, in UTF-8" do
          [:auto, nil].each do |format|
            category = RocketJob::Category::Input.new(format: format, encoding: "Windows-1252", invalid_characters: :replace)

            assert_nil category.upload_path("people.xlsx").setting(:encode), "Format #{format.inspect}"
          end
        end
      end

      describe "#copy_slices" do
        it "checks a file in a format whose rows are values, such as Parquet, against the contract before it uploads it" do
          contract = IOStreams::Contract.new({"fields" => [{"name" => "id", "type" => "integer"}]})
          checked  = []
          path     = Object.new
          path.define_singleton_method(:dup) { self }
          path.define_singleton_method(:schema) { |_schema| self }
          path.define_singleton_method(:as) do |as|
            checked << as
            self
          end
          path.define_singleton_method(:validate_contract!) { raise IOStreams::Errors::InvalidHeader, "missing id" }
          category = RocketJob::Category::Input.new(format: :parquet)

          assert_raises(IOStreams::Errors::InvalidHeader) { category.copy_slices(path, nil, contract: contract) }
          assert_equal [contract], checked
        end
      end

      describe "#write_slices" do
        # A store of slices that keeps each slice that IOStreams writes to it.
        let(:store) do
          Class.new do
            include IOStreams::Slice::Target

            attr_reader :slices

            def write_slice(slice)
              (@slices ||= []) << slice
            end
          end.new
        end

        # Returns [Array] the header row, format and rows of the slice that the supplied category writes the records
        # that the block writes to.
        def written(category, &)
          category.write_slices(store, &)
          slice = store.slices.first
          [slice.header, slice.format, slice.rows]
        end

        it "holds the lines of a format of text after the header row, also without a schema" do
          assert_equal [%w[name], :csv, %w[Jack]], written(RocketJob::Category::Input.new(format: :csv)) { |io| io << "name" << "Jack" }
        end

        it "holds the records of a format whose rows are Ruby objects as they are" do
          assert_equal [nil, :hash, [{"name" => "Jack"}]],
                       written(RocketJob::Category::Input.new(format: :hash)) { |io| io << {"name" => "Jack"} }
        end

        it "holds the records of a format whose rows are Ruby objects, whatever the file name of an earlier upload" do
          category = RocketJob::Category::Input.new(format: :hash, file_name: "people.xlsx")

          assert_equal [nil, :hash, [{"name" => "Jack"}]], written(category) { |io| io << {"name" => "Jack"} }
        end

        it "reads a format of :auto from the file name, otherwise CSV" do
          assert_equal [%w[name], :csv, %w[Jack]], written(RocketJob::Category::Input.new(format: :auto)) { |io| io << "name" << "Jack" }
        end
      end

      describe "#parse_records" do
        let(:schema) { {"fields" => [{"name" => "name"}, {"name" => "age", "type" => "integer"}]} }

        def parse_records(category, records)
          parsed = []
          category.parse_records(records) { |record| parsed << record }
          parsed
        end

        it "reads the rows of a file by the header row that they carry, with the schema" do
          schema   = {"fieldsMatch" => "subset", "fields" => [{"name" => "first_name"}, {"name" => "age", "type" => "integer"}]}
          category = RocketJob::Category::Input.new(format: :csv, schema: schema)
          rows     = IOStreams::Slice.new(["21,12345,Jack", ""], header: ["Age", "Zip", "First Name"], format: :csv)

          assert_equal [{"first_name" => "Jack", "age" => 21}, nil], parse_records(category, rows)
        end

        it "reads the rows of a file without a schema by their header row, cleansed" do
          category = RocketJob::Category::Input.new(format: :csv)
          rows     = IOStreams::Slice.new(["Jack,21"], header: ["First Name", "AGE"], format: :csv)

          assert_equal [{"first_name" => "Jack", "age" => "21"}], parse_records(category, rows)
        end

        it "parses each other record on its own" do
          category = RocketJob::Category::Input.new(format: :csv, columns: %w[name age])

          assert_equal [{"name" => "Jack", "age" => "21"}, nil], parse_records(category, ["Jack,21", ""])
        end

        it "keeps the records of a category without a format" do
          assert_equal ["Jack,21", 5], parse_records(RocketJob::Category::Input.new, ["Jack,21", 5])
        end

        describe "the typed rows of a slice without a header row" do
          let(:rows) { IOStreams::Slice.new([%w[Jack 21], %w[Jill 22]], format: :array) }

          it "reads every row by the fields of the schema, in order" do
            category = RocketJob::Category::Input.new(format: :array, schema: schema)

            assert_equal [{"name" => "Jack", "age" => 21}, {"name" => "Jill", "age" => 22}], parse_records(category, rows)
          end

          it "raises without a schema, which would name their columns, rather than reading the first row as the header row" do
            assert_raises(ArgumentError) { parse_records(RocketJob::Category::Input.new(format: :array), rows) }
          end

          it "keeps every row of a category without a format, such as the ranges of a Range" do
            ranges = IOStreams::Slice.new([[1, 100], [101, 200]], format: :array)

            assert_equal [[1, 100], [101, 200]], parse_records(RocketJob::Category::Input.new, ranges)
          end

          it "reads the records of the :hash format by the schema" do
            category = RocketJob::Category::Input.new(format: :hash, schema: schema)
            records  = IOStreams::Slice.new([{"name" => "Jack", "age" => 21}], format: :hash)

            assert_equal [{"name" => "Jack", "age" => 21}], parse_records(category, records)
          end
        end

        it "raises for a record that cannot be read, after yielding the records before it" do
          category = RocketJob::Category::Input.new(format: :csv, schema: schema)
          rows     = IOStreams::Slice.new(["Jack,21", "Jill,x"], header: %w[name age], format: :csv)
          parsed   = []

          assert_raises(IOStreams::Errors::InvalidValue) do
            category.parse_records(rows) { |record| parsed << record }
          end
          assert_equal [{"name" => "Jack", "age" => 21}], parsed
        end

        it "reads a schema held in a file once" do
          IOStreams.temp_file("input_test", ".json") do |path|
            path.write(JSON.generate(schema))
            category = RocketJob::Category::Input.new(format: :csv, schema: path.to_s)
            rows     = IOStreams::Slice.new(["Jack,21"], header: %w[name age], format: :csv)

            assert_equal [{"name" => "Jack", "age" => 21}], parse_records(category, rows)
            path.delete

            assert_equal [{"name" => "Jack", "age" => 21}], parse_records(category, rows)
          end
        end

        it "reads a schema held in a file again once it is set" do
          category = RocketJob::Category::Input.new(format: :csv, schema: "/does/not/exist/schema.json")
          rows     = IOStreams::Slice.new(["Jack,21"], header: %w[name age], format: :csv)

          assert_raises(Errno::ENOENT) { parse_records(category, rows) }
          category.schema = schema

          assert_equal [{"name" => "Jack", "age" => 21}], parse_records(category, rows)
        end

        it "reads a schema held in a file once, until the schema is set" do
          IOStreams.temp_file("input_test", ".json") do |path|
            path.write(JSON.generate(schema))
            category = RocketJob::Category::Input.new(format: :csv, schema: path.to_s)
            rows     = IOStreams::Slice.new(["Jack,21"], header: %w[name age], format: :csv)

            assert_equal [{"name" => "Jack", "age" => 21}], parse_records(category, rows)
            path.write("not json")
            category.file_name = "people.csv"
            category.format    = :csv

            assert_equal [{"name" => "Jack", "age" => 21}], parse_records(category, rows)

            category.schema = path.to_s
            error = assert_raises(ArgumentError) { parse_records(category, rows) }
            assert_includes error.message, "Invalid schema in"
          end
        end

        it "raises ArgumentError for a schema file that is not a valid schema" do
          IOStreams.temp_file("input_test", ".json") do |path|
            path.write(JSON.generate("fields" => [{"name" => "name"}], "fieldMatch" => "exact"))
            category = RocketJob::Category::Input.new(format: :csv, schema: path.to_s)
            rows     = IOStreams::Slice.new(["Jack"], header: %w[name], format: :csv)

            error = assert_raises(ArgumentError) { parse_records(category, rows) }
            assert_includes error.message, "Invalid schema in"
          end
        end
      end
    end
  end
end

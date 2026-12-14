require_relative "../test_helper"

module Batch
  # How tabular input is read during upload, in each mode, and parsed by the workers, with and without a schema.
  # Every file of a tabular format is uploaded in slices that each hold its header row, see IOStreams::Slice.
  class TabularInputTest < Minitest::Test
    class TabularJob < RocketJob::Job
      include RocketJob::Batch

      self.destroy_on_complete = false

      input_category format: :csv
      output_category

      def perform(record)
        record
      end
    end

    describe "Tabular input" do
      let(:job) { TabularJob.new }
      let(:csv) { "Name,Age,Extra\nJack,21,x\nJill,22,y\n" }
      let(:json) { %({"Name":"Jack","age":21,"extra":"x"}\n{"name":"Jill","age":22}\n) }

      after do
        job.cleanup!
      end

      def with_file(extension, data, &)
        IOStreams.temp_file("tabular_input_test", extension) do |path|
          ::File.write(path.to_s, data)
          yield(path.to_s)
        end
      end

      def upload(extension, data, **)
        with_file(extension, data) { |file_name| job.upload(file_name, **) }
      end

      # Saves the job with the supplied mode in its input category, as Rocket Job 7 saved it, and reads it back, as v8
      # reads it from the database, see Category::Input#convert_saved_mode.
      def saved_v7_mode(mode)
        job.save!
        TabularJob.collection.update_one({_id: job.id}, {"$set" => {"input_categories.0.mode" => mode.to_s}})
        job.reload
      end

      def input_records
        job.input.collect(&:to_a).flatten(1)
      end

      def output_records
        job.save!
        job.perform_now
        job.output.collect(&:to_a).flatten(1)
      end

      describe "upload" do
        it "uploads lines by default, in slices that hold the header row of the file, as it is" do
          assert_equal 2, upload(".csv", csv)

          assert_nil job.input_category.columns
          assert_equal %w[Name Age Extra], job.input.first.records.header
          assert_equal ["Jack,21,x", "Jill,22,y"], input_records
          assert_equal [
            {"name" => "Jack", "age" => "21", "extra" => "x"},
            {"name" => "Jill", "age" => "22", "extra" => "y"}
          ], output_records
        end

        it "uploads the slices of a file of slice_size rows, each of which holds the header row" do
          job.input_category.slice_size = 2

          assert_equal 3, upload(".csv", "#{csv}Joe,23,z\n")

          assert_equal [2, 1], job.input.collect(&:size)
          assert_equal([%w[Name Age Extra]] * 2, job.input.collect { |slice| slice.records.header })
        end

        it "raises for the :array mode, which v8 removed, and uploads nothing" do
          saved_v7_mode(:array)

          error = assert_raises(ArgumentError) { upload(".csv", csv) }
          assert_equal "Input category main: mode: was removed in Rocket Job v8: use validate_rows: true in place of " \
                       "mode: :hash, which parses each row of a file in the category's format when it is uploaded, " \
                       "and remove mode: :array, since the workers parse the lines of a file in the category's format, " \
                       "see https://rocketjob.reidmorrison.com/upgrading.html#replace-the-hash-mode-with-validate_rows",
                       error.message
          assert_raises(ArgumentError) do
            job.upload do |records|
              records << "Name,Age"
            end
          end
          assert_equal 0, job.input.count
        end

        it "raises for stream_mode, which v8 removed, naming what replaces it, before anything is read" do
          message = "stream_mode: was removed in Rocket Job v8: use validate_rows: true in place of stream_mode: :hash " \
                    "to parse each row of a file in the input category's format when it is uploaded, and to read a " \
                    "file into Hashes, set the format of the input category, such as to :auto, see " \
                    "https://rocketjob.reidmorrison.com/upgrading.html#replace-the-hash-mode-with-validate_rows"

          [:hash, :line, nil].each do |stream_mode|
            error = assert_raises(ArgumentError) { upload(".csv", csv, stream_mode: stream_mode) }
            assert_equal message, error.message
          end
          assert_raises(ArgumentError) { job.upload(stream_mode: :hash) { |records| records << "Name" } }
          assert_raises(ArgumentError) { job.upload(1..10, stream_mode: :line) }
          assert_equal 0, job.input.count
        end

        it "reads a file with format: :auto into the Hashes that stream_mode: :hash read without a format in v7" do
          job.input_category.format = :auto

          assert_equal 2, upload(".csv", csv)

          assert_equal [
            {"name" => "Jack", "age" => "21", "extra" => "x"},
            {"name" => "Jill", "age" => "22", "extra" => "y"}
          ], output_records
        end

        it "reads a JSON file with format: :auto into the Hashes that stream_mode: :hash read in v7, with their keys" do
          job.input_category.format = :auto

          assert_equal 2, upload(".json", json)

          assert_equal [{"Name" => "Jack", "age" => 21, "extra" => "x"}, {"name" => "Jill", "age" => 22}], output_records
        end

        it "processes the arrays of a file that Rocket Job 7 uploaded in :array mode" do
          job.input_category.columns = %w[name age extra]
          job.upload_slice([%w[Jack 21 x], %w[Jill 22 y]])

          assert_equal [
            {"name" => "Jack", "age" => "21", "extra" => "x"},
            {"name" => "Jill", "age" => "22", "extra" => "y"}
          ], output_records
        end

        it "processes the lines of a file that Rocket Job 7 uploaded under a header row with a blank column" do
          # Rocket Job 7 kept the header row `Name,,Age` as these columns.
          job.input_category.columns = ["name", "", "age"]
          job.upload_slice(["Jack,x,21", "Jill,,22"])

          assert_equal [{"name" => "Jack", "age" => "21"}, {"name" => "Jill", "age" => "22"}], output_records
        end

        it "processes the arrays that Rocket Job 7 uploaded into a category saved with the :array mode" do
          job.input_category.columns = %w[name age extra]
          saved_v7_mode(:array)
          job.upload_slice([%w[Jack 21 x], %w[Jill 22 y]])

          assert_equal "array", job.input_category.attributes["mode"]
          assert_equal [
            {"name" => "Jack", "age" => "21", "extra" => "x"},
            {"name" => "Jill", "age" => "22", "extra" => "y"}
          ], output_records
        end

        it "parses each row with validate_rows, and uploads the lines, which the workers read into hashes" do
          job.input_category.validate_rows = true

          assert_equal 2, upload(".csv", csv)

          assert_equal ["Jack,21,x", "Jill,22,y"], input_records
          assert_equal [
            {"name" => "Jack", "age" => "21", "extra" => "x"},
            {"name" => "Jill", "age" => "22", "extra" => "y"}
          ], output_records
        end

        describe "validate_rows" do
          let(:malformed) { %(#{csv}Joe,"23"x,z\n) }

          it "rejects a row that cannot be parsed, and uploads nothing, which is uploaded without it" do
            job.input_category.validate_rows = true

            assert_raises(CSV::MalformedCSVError) { upload(".csv", malformed) }
            assert_equal 0, job.input.count
            assert_equal 0, job.record_count.to_i

            job.input_category.validate_rows = false

            assert_equal 3, upload(".csv", malformed)
          end

          it "of the upload is used in place of the category's" do
            job.input_category.validate_rows = true

            assert_equal 3, upload(".csv", malformed, validate_rows: false)

            job.input_category.validate_rows = false

            assert_raises(CSV::MalformedCSVError) { upload(".csv", malformed, validate_rows: true) }
            assert_equal 3, job.record_count
          end

          it "is read from the :hash mode that Rocket Job 7 saved" do
            saved_v7_mode(:hash)

            assert_raises(CSV::MalformedCSVError) { upload(".csv", malformed) }
            assert_equal 3, upload(".csv", malformed, validate_rows: false)
          end

          it "of the category, when false, is used in place of the :hash mode that Rocket Job 7 saved" do
            job.input_category.validate_rows = false
            saved_v7_mode(:hash)

            assert_equal 3, upload(".csv", malformed)
          end

          it "rejects a line written to the block of an upload that cannot be parsed, and uploads nothing" do
            assert_raises(CSV::MalformedCSVError) do
              job.upload(validate_rows: true) do |records|
                records << "Name,Age"
                records << %(Joe,"23"x)
              end
            end
            assert_equal 0, job.input.count
          end

          it "raises without a format, whose records are uploaded as they are" do
            job.input_category.format = nil

            error = assert_raises(ArgumentError) { upload(".csv", csv, validate_rows: true) }
            assert_includes error.message, "Input category main: validate_rows: needs a format"
            assert_raises(ArgumentError) { job.upload(validate_rows: true) { |records| records << "Jack" } }
            assert_equal 0, job.input.count
          end
        end

        it "uploads the lines of a file into a category without a format, also in the :hash mode that Rocket Job 7 saved" do
          job.input_category.format = nil
          saved_v7_mode(:hash)

          assert_equal 3, upload(".csv", csv)
          assert_equal ["Name,Age,Extra", "Jack,21,x", "Jill,22,y"], output_records
        end

        it "reads a file into hashes, in the format of its file name, with the :auto format" do
          job.input_category.format = :auto

          assert_equal 2, upload(".csv", csv)
          assert_equal [
            {"name" => "Jack", "age" => "21", "extra" => "x"},
            {"name" => "Jill", "age" => "22", "extra" => "y"}
          ], output_records
        end

        describe "the :text format" do
          let(:text) { "hello\n\nworld\n" }

          it "gives perform each line of a file as a String, a blank line too" do
            job.input_category.format = :text

            assert_equal 3, upload(".text", text)
            assert_equal ["hello", "", "world"], output_records
          end

          it "gives perform each line of a .text file as a String, with the :auto format" do
            job.input_category.format = :auto
            upload(".text", text)

            assert_equal :text, job.input_category.format
            assert_equal ["hello", "", "world"], output_records
          end

          it "gives perform each line written to a block as a String" do
            job.input_category.format = :text
            job.upload do |lines|
              lines << "hello"
              lines << "world"
            end

            assert_equal %w[hello world], output_records
          end

          it "gives perform each line of a slice that upload_slice uploads as a String, a blank line too" do
            job.input_category.format = :text
            job.upload_slice(["hello", "", "world"])

            assert_equal ["hello", "", "world"], output_records
          end

          it "parses the lines of a file uploaded without a format by the format that the category has since" do
            job.input_category.format = nil
            upload(".text", "name,age\n")
            job.input_category.format = :csv

            assert_raises(ArgumentError) { output_records }
          end

          it "reads each line by the field of a schema, which gives a blank line as nil, so it is not output" do
            job.input_category.format = :text
            job.input_category.schema = {"fields" => [{"name" => "line"}]}
            upload(".text", text)

            assert_equal [{"line" => "hello"}, {"line" => "world"}], output_records
          end
        end

        it "uploads every record of JSON with validate_rows, which has no header row, and keeps its keys" do
          job.input_category.format        = :json
          job.input_category.validate_rows = true

          assert_equal 2, upload(".json", json)
          assert_nil job.input.first.records.header
          assert_equal [{"Name" => "Jack", "age" => 21, "extra" => "x"}, {"name" => "Jill", "age" => 22}], output_records
        end

        it "processes the lines of a file that Rocket Job 7 uploaded, by the header row that it kept in columns" do
          job.input_category.columns = %w[name age extra]
          job.upload_slice(["Jack,21,x", "Jill,22,y"])

          assert_equal [
            {"name" => "Jack", "age" => "21", "extra" => "x"},
            {"name" => "Jill", "age" => "22", "extra" => "y"}
          ], output_records
        end
      end

      describe "a second file" do
        it "is uploaded into the same category, validated or not, and each row is read by the header row of its file" do
          [false, true].each do |validate_rows|
            job.input_category.validate_rows = validate_rows
            upload(".csv", csv)
            upload(".csv", "Name,City\nJoe,Boston\n")
          end

          assert_equal 6, job.record_count
          assert_equal [{"name" => "Joe", "city" => "Boston"}], output_records.last(1)
        end

        it "that fails keeps the records of the first" do
          upload(".csv", csv)
          assert_raises(RuntimeError) do
            job.upload do |io|
              io << "Name,City"
              io << "Joe,Boston"
              raise "upload failed"
            end
          end

          assert_equal 2, job.record_count
          assert_equal ["Jack,21,x", "Jill,22,y"], input_records
        end

        it "without a header row is uploaded into a category whose schema describes its columns" do
          job.input_category.schema = {"header" => false, "fields" => [{"name" => "name"}, {"name" => "age"}]}
          upload(".csv", "Jack,21\n")
          upload(".csv", "Jill,22\n")

          assert_equal [{"name" => "Jack", "age" => "21"}, {"name" => "Jill", "age" => "22"}], output_records
        end

        it "of JSON is uploaded in :line mode" do
          job.input_category.format = :json
          upload(".json", %({"name":"Jack"}\n))
          upload(".json", %({"name":"Jill"}\n))

          assert_equal 2, job.record_count
        end
      end

      describe "a failed upload" do
        it "keeps none of its records, so the file can be uploaded again" do
          assert_raises(RuntimeError) do
            job.upload do |io|
              io << "Name,Age,Extra"
              io << "Jack,21,x"
              raise "upload failed"
            end
          end

          assert_equal 0, job.input.count

          upload(".csv", csv)

          assert_equal ["Jack,21,x", "Jill,22,y"], input_records
          assert_nil job.input_category.columns
        end

        it "keeps a format of :auto and no file name, so that another file is read in its own format" do
          job.input_category.format = :auto
          assert_raises(ArgumentError) { upload(".psv", "name|age\nJack|21\n", unknown: true) }

          assert_equal :auto, job.input_category.format
          assert_nil job.input_category.file_name

          upload(".csv", csv)

          assert_equal :csv, job.input_category.format
          assert_equal ["Jack,21,x", "Jill,22,y"], input_records
        end
      end

      describe "csv" do
        it "keeps a quoted value with a line break in one record, whatever the file name" do
          upload(".txt", %(name,note\nJack,"line one\nline two"\n))

          assert_equal [{"name" => "Jack", "note" => "line one\nline two"}], output_records
        end
      end

      describe "blank lines before the header row" do
        let(:csv) { "\n  \nName,Age\nJack,21\n" }

        it "skips them, and reads the header row after them" do
          assert_equal 1, upload(".csv", csv)

          assert_equal %w[Name Age], job.input.first.records.header
          assert_equal [{"name" => "Jack", "age" => "21"}], output_records
        end

        it "skips them with a schema" do
          job.input_category.schema = {"fields" => [{"name" => "name"}, {"name" => "age", "type" => "integer"}]}

          assert_equal 1, upload(".csv", csv)

          # Each slice carries the header row of its file, as it is in the file, rather than the category.
          assert_nil job.input_category.columns
          assert_equal %w[Name Age], job.input.first.records.header
          assert_equal [{"name" => "Jack", "age" => 21}], output_records
        end

        it "skips them when they are written to a block" do
          count =
            job.upload do |records|
              records << ""
              records << "Name,Age"
              records << "Jack,21"
            end

          assert_equal 1, count
          assert_equal %w[Name Age], job.input.first.records.header
          assert_equal [{"name" => "Jack", "age" => "21"}], output_records
        end
      end

      describe "without a schema" do
        it "rejects the options of reading lines, which v8 removed, before anything is uploaded" do
          error = assert_raises(ArgumentError) { upload(".csv", csv, delimiter: "\r\n") }

          assert_match(/\Adelimiter: was removed in Rocket Job v8, which reads the lines of a file itself/, error.message)
          assert_equal 0, job.input.count
        end

        it "rejects a schema set on the path, since the workers read each slice without one" do
          with_file(".csv", csv) do |file_name|
            path  = IOStreams.path(file_name).schema({"fields" => [{"name" => "name"}]})
            error = assert_raises(ArgumentError) { job.upload(path) }

            assert_includes error.message, "Set the schema of the file uploaded into input category main on the category"
          end
          assert_equal 0, job.input.count
        end

        it "uploads the Hashes that the block of an upload writes" do
          job.upload do |records|
            records << {"name" => "Jack", "age" => "21"}
          end

          assert_equal [{"name" => "Jack", "age" => "21"}], output_records
        end

        it "uploads the Arrays that the block of an upload writes, after a header row" do
          job.upload do |records|
            records << %w[name age]
            records << %w[Jack 21]
          end

          assert_equal [{"name" => "Jack", "age" => "21"}], output_records
        end

        it "raises for a record of another kind than the first that the block of an upload writes" do
          error = assert_raises(ArgumentError) do
            job.upload do |records|
              records << "name,age"
              records << {"name" => "Jack"}
            end
          end
          assert_includes error.message, "Hash"
          assert_equal 0, job.input.count
        end

        it "does not read the lines that upload_slice uploads by the header row of a file uploaded before" do
          upload(".csv", csv)
          job.upload_slice(["Joe,23,z"])

          error = assert_raises(ArgumentError) { output_records }
          assert_includes error.message, "The :csv rows have no header row"
        end

        it "uploads a Hash written to the block of an upload into a category without a format, as it is" do
          job.input_category.format = nil
          job.upload do |records|
            records << {"name" => "Jack"}
          end

          assert_equal [{"name" => "Jack"}], output_records
        end
      end

      describe "fixed width" do
        before do
          job.input_category.format = :fixed
          job.input_category.schema = {
            "fields" => [{"name" => "name", "type" => "string", "width" => 10}, {"name" => "zip", "width" => 5}]
          }
        end

        it "reads ASCII" do
          upload(".txt", "Jack      54321\n")

          assert_equal [{"name" => "Jack", "zip" => "54321"}], output_records
        end

        it "uploads each line with validate_rows, which the workers read by the schema" do
          job.input_category.validate_rows = true
          upload(".txt", "Jack      54321\nJill      12345\n")

          assert_equal ["Jack      54321", "Jill      12345"], input_records
          assert_equal [{"name" => "Jack", "zip" => "54321"}, {"name" => "Jill", "zip" => "12345"}], output_records
        end

        it "replaces non-printable characters with spaces, so that the columns stay in place" do
          upload(".txt", "Jack#{"\x00" * 6}54321\n")

          assert_equal [{"name" => "Jack", "zip" => "54321"}], output_records
        end

        it "rejects a character that is not ASCII, and uploads nothing" do
          with_file(".txt", "Jos\xE9      12345\n".b) do |file_name|
            assert_raises(Encoding::UndefinedConversionError) { job.upload(file_name) }
          end

          assert_equal 0, job.input.count
        end

        it "reads the encoding set on the path" do
          with_file(".txt", "Jos\xE9      12345\n".b) do |file_name|
            job.upload(IOStreams.path(file_name).encoding("ISO-8859-1:UTF-8"))
          end

          assert_equal [{"name" => "José", "zip" => "12345"}], output_records
        end

        it "reads UTF-8 whose sizes count characters, when set on the path" do
          with_file(".txt", "José      12345\n") do |file_name|
            job.upload(IOStreams.path(file_name).encoding("UTF-8"))
          end

          assert_equal [{"name" => "José", "zip" => "12345"}], output_records
        end

        it "replaces characters that are not ASCII when the path supplies replace" do
          with_file(".txt", "Jos\xE9      12345\n".b) do |file_name|
            job.upload(IOStreams.path(file_name).encoding(replace: " "))
          end

          assert_equal [{"name" => "Jos", "zip" => "12345"}], output_records
        end

        it "uploads each line in the :hash mode that Rocket Job 7 saved, after reading it, which the workers read by the schema" do
          saved_v7_mode(:hash)
          upload(".txt", "Jack      54321\nJill      12345\n")

          assert_equal ["Jack      54321", "Jill      12345"], input_records
          assert_equal [{"name" => "Jack", "zip" => "54321"}, {"name" => "Jill", "zip" => "12345"}], output_records
        end

        it "uploads the first line, since the file has no header row" do
          upload(".txt", "Jill      12345\nJack      54321\n")

          assert_equal ["Jill      12345", "Jack      54321"], input_records
        end

        it "fails a record whose integer column is not a number" do
          job.input_category.schema["fields"].last["type"] = "integer"
          upload(".txt", "Jack        N/A\n")

          assert_raises(IOStreams::Errors::InvalidValue) { output_records }
        end

        it "raises without a schema, which gives the width of each field" do
          job.input_category.schema = nil

          error = assert_raises(ArgumentError) { upload(".txt", "Jack      54321\n") }
          assert_includes error.message, "The :fixed format needs a schema"
        end
      end

      describe "schema" do
        let(:schema) do
          {
            "fields" => [
              {"name" => "name", "type" => "string"},
              {"name" => "age", "type" => "integer"},
              {"name" => "balance", "type" => "number"},
              {"name" => "joined", "type" => "date"}
            ]
          }
        end
        let(:typed) { {"name" => "Jack", "age" => 21, "balance" => BigDecimal("12.5"), "joined" => Date.new(2026, 10, 13)} }
        let(:people) { "name,age,balance,joined\nJack,21,12.50,2026-10-13\n" }

        before do
          job.input_category.schema = schema
        end

        it "passes typed values to perform" do
          upload(".csv", people)

          assert_equal [typed], output_records
        end

        it "rejects the options of reading lines, which v8 removed, before anything is uploaded" do
          job.input_category.format = :auto
          error = assert_raises(ArgumentError) { upload(".csv", people, delimiter: "\r\n") }

          assert_match(/\Adelimiter: was removed in Rocket Job v8, which reads the lines of a file itself/, error.message)
          assert_equal 0, job.input.count
          # The category is as it was, so that another file is read in its own format.
          assert_equal :auto, job.input_category.format
          assert_nil job.input_category.file_name
        end

        it "uploads the lines written to a block in the format of the file name, when the format is :auto" do
          job.input_category.format = :auto
          job.upload(file_name: "people.psv") do |records|
            records << "name|age|balance|joined"
            records << "Jack|21|12.50|2026-10-13"
          end

          assert_equal :psv, job.input_category.format
          assert_equal :psv, job.input.first.records.format
          assert_equal [typed], output_records
        end

        it "uploads the lines written to a block as CSV, when the format is :auto and there is no file name" do
          job.input_category.format = :auto
          job.upload do |records|
            records << "name,age,balance,joined"
            records << "Jack,21,12.50,2026-10-13"
          end

          assert_equal :csv, job.input_category.format
          assert_equal [typed], output_records
        end

        it "keeps a format of :auto when the block of the upload raises" do
          job.input_category.format = :auto
          assert_raises(RuntimeError) do
            job.upload(file_name: "people.psv") do |records|
              records << "name|age|balance|joined"
              raise "failed"
            end
          end

          assert_equal :auto, job.input_category.format
          assert_equal 0, job.input.count
        end

        it "matches the header row to the fields whatever its case and punctuation, and keeps it as it is" do
          upload(".csv", "Name,AGE,Balance,Joined\nJack,21,12.50,2026-10-13\n")

          assert_equal %w[Name AGE Balance Joined], job.input.first.records.header
          assert_equal [typed], output_records
        end

        it "rejects a column that the schema does not list, and uploads nothing" do
          assert_raises(IOStreams::Errors::InvalidHeader) { upload(".csv", "name,age,balance,joined,extra\n") }
          assert_equal 0, job.input.count
        end

        it "skips the columns that a subset schema does not list" do
          job.input_category.schema = schema.merge("fieldsMatch" => "subset")
          upload(".csv", "extra,joined,balance,age,name\nx,2026-10-13,12.50,21,Jack\n")

          assert_equal [typed], output_records
        end

        it "uploads each line with validate_rows, after parsing it, so that a date reaches perform as a date" do
          job.input_category.validate_rows = true
          upload(".csv", people)

          assert_equal ["Jack,21,12.50,2026-10-13"], input_records
          assert_equal [typed], output_records
        end

        it "rejects a value that is not valid with validate_rows, and uploads nothing" do
          job.input_category.validate_rows = true
          assert_raises(IOStreams::Errors::InvalidValue) { upload(".csv", "#{people}Jill,x,1,2026-10-13\n") }

          assert_equal 0, job.input.count
          assert_equal 0, job.record_count.to_i
        end

        it "uploads files whose columns are in another order into the same category" do
          job.input_category.schema = schema.merge("fieldsMatch" => "equal")
          upload(".csv", people)
          upload(".csv", "joined,name,balance,age\n2026-10-14,Jill,1.5,22\n")
          jill = {"name" => "Jill", "age" => 22, "balance" => BigDecimal("1.5"), "joined" => Date.new(2026, 10, 14)}

          assert_equal 2, job.record_count
          assert_equal [typed, jill], output_records
        end

        it "uploads nothing for a file with only a header row" do
          assert_equal 0, upload(".csv", "Name,AGE,Balance,Joined\n")
          assert_equal 0, job.input.count
        end

        it "fails the record whose value is not valid, which is processed again once it is corrected" do
          upload(".csv", "#{people}Jill,x,1,2026-10-13\nBob,23,2,2026-10-15\n")
          job.save!
          job.start!
          job.rocket_job_work(RocketJob::Worker.new, false)
          slice = job.input.first

          assert_predicate job, :failed?
          assert_equal 2, slice.processing_record_number
          assert_equal "Jill,x,1,2026-10-13", slice.failed_record

          slice.replace_record(1, "Jill,22,1,2026-10-13")
          slice.save!
          job.retry!
          job.rocket_job_work(RocketJob::Worker.new, false)
          names = job.output.collect(&:to_a).flatten(1).collect { |record| record["name"] }

          assert_predicate job, :completed?
          assert_equal %w[Jack Jill Bob], names
        end

        it "reads a file without a header row" do
          job.input_category.schema = schema.merge("header" => false)
          upload(".csv", "Jack,21,12.50,2026-10-13\n")

          assert_equal [typed], output_records
        end

        it "reads the schema from a file" do
          IOStreams.temp_file("tabular_input_test", ".json") do |path|
            path.write(JSON.generate(schema))
            job.input_category.schema = path.to_s
            upload(".csv", people)
          end

          assert_equal [typed], output_records
        end

        describe "lines written to a block" do
          let(:jill) { {"name" => "Jill", "age" => 22, "balance" => BigDecimal("1.5"), "joined" => Date.new(2026, 10, 14)} }

          it "are read after the header row written first" do
            count =
              job.upload do |records|
                records << ""
                records << "Name,AGE,Balance,Joined"
                records << "Jack,21,12.50,2026-10-13"
              end

            assert_equal 1, count
            assert_nil job.input_category.columns
            assert_equal %w[Name AGE Balance Joined], job.input.first.records.header
            assert_equal [typed], output_records
          end

          it "are read in slices that each hold the header row" do
            job.input_category.slice_size = 2
            job.upload do |records|
              records << "name,age,balance,joined"
              3.times do
                records << "Jack,21,12.50,2026-10-13"
              end
              records << "Jill,22,1.5,2026-10-14"
            end

            # Each slice holds `slice_size` rows after the header row, as for a file.
            sizes   = job.input.collect(&:size)
            headers = job.input.collect { |slice| slice.records.header }

            assert_equal 4, job.record_count
            assert_equal [2, 2], sizes
            assert_equal [%w[name age balance joined]] * 2, headers
            assert_equal [typed, typed, typed, jill], output_records
          end

          it "are read with one tabular, which reads the header row once" do
            job.input_category.slice_size = 2
            built = 0
            new   = IOStreams::Schema.method(:new)
            IOStreams::Schema.stub(:new, lambda { |descriptor|
              built += 1
              new.call(descriptor)
            }) do
              job.upload do |records|
                records << "name,age,balance,joined"
                9.times do
                  records << "Jack,21,12.50,2026-10-13"
                end
              end
            end

            assert_equal 1, built
            assert_equal 5, job.input.count
          end

          it "written before the block breaks out are uploaded" do
            job.upload do |records|
              records << "name,age,balance,joined"
              records << "Jack,21,12.50,2026-10-13"
              break
            end

            assert_equal ["Jack,21,12.50,2026-10-13"], input_records
            assert_equal %w[name age balance joined], job.input.first.records.header
          end

          it "can follow a file in the same category" do
            upload(".csv", people)
            job.upload do |records|
              records << "name,age,balance,joined"
              records << "Jill,22,1.5,2026-10-14"
            end

            assert_equal [typed, jill], output_records
          end

          it "with only a header row upload nothing" do
            assert_equal(0, job.upload { |records| records << "Name,AGE,Balance,Joined" })
            assert_equal 0, job.input.count
          end

          it "of JSON have no header row" do
            job.input_category.format = :json
            job.upload do |records|
              records << %({"name":"Jack","age":21,"balance":"12.50","joined":"2026-10-13"})
              records << %({"name":"Jill","age":22,"balance":"1.5","joined":"2026-10-14"})
            end

            assert_equal [typed, jill], output_records
          end

          it "with a header row that does not match the schema upload nothing" do
            assert_raises(IOStreams::Errors::InvalidHeader) do
              job.upload do |records|
                records << "name,height"
                records << "Jack,2"
              end
            end

            assert_equal 0, job.input.count
          end

          it "uploads Hashes written to a block, which are read by the schema" do
            job.upload do |records|
              records << {"name" => "Jack", "age" => "21", "balance" => "12.5", "joined" => "2026-10-13"}
            end

            assert_equal 21, output_records.first["age"]
          end
        end
      end

      describe "on_first, which v8 removed" do
        let(:removed_message) do
          "on_first: was removed in Rocket Job v8: Rocket Job reads the header row itself, which the category's " \
            "schema checks, and to leave out the first record of a file without a header row, upload with a block " \
            "that writes the other lines, see https://rocketjob.reidmorrison.com/upgrading.html#replace-on_first"
        end

        it "raises when it is supplied to upload a file, before the file is read" do
          error = assert_raises(ArgumentError) { upload(".csv", csv, on_first: ->(_row) {}) }

          assert_equal removed_message, error.message
          assert_equal 0, job.input.count
          assert_nil job.input_category.columns
        end

        it "raises when it is supplied to upload a block, before the block is called" do
          called = false
          error  = assert_raises(ArgumentError) { job.upload(on_first: nil) { called = true } }

          assert_equal removed_message, error.message
          refute called
        end

        it "raises when it is supplied to upload a range" do
          error = assert_raises(ArgumentError) { job.upload(1..10, on_first: ->(_row) {}) }

          assert_equal removed_message, error.message
          assert_equal 0, job.input.count
        end
      end

      describe "the column options, which v8 removed" do
        let(:removed_message) do
          "were removed in Rocket Job v8, describe the columns of the file with the category's schema instead, see " \
            "#{RocketJob::Category::Base::REMOVED_OPTIONS_GUIDE}"
        end

        it "raise when they are supplied to upload" do
          error = assert_raises(ArgumentError) do
            upload(".csv", csv, allowed_columns: %w[name age], cleanse_header: false)
          end

          assert_equal "allowed_columns:, cleanse_header: #{removed_message}", error.message
          assert_equal 0, job.input.count
        end

        it "raise when they are nil, since IOStreams reads a nil cleanse_header as false" do
          error = assert_raises(ArgumentError) do
            upload(".csv", csv, validate_rows: true, cleanse_header: nil, skip_unknown: nil)
          end

          assert_equal "cleanse_header:, skip_unknown: #{removed_message}", error.message
          assert_equal 0, job.input.count
        end

        it "raise when a file is uploaded into a category saved with one, before the file is read" do
          job.input_category.attributes["skip_unknown"] = true

          error = assert_raises(ArgumentError) { upload(".csv", csv) }
          assert_equal "Input category main: skip_unknown was removed in Rocket Job v8, describe the columns of the " \
                       "file with the category's schema instead, see #{RocketJob::Category::Base::REMOVED_OPTIONS_GUIDE}",
                       error.message
          assert_raises(ArgumentError) do
            job.upload do |records|
              records << "Name,Age"
            end
          end
          assert_equal 0, job.input.count
        end

        it "raise when a worker reads a slice of a category saved with one" do
          upload(".csv", csv)
          job.input_category.attributes["allowed_columns"] = %w[name]

          error = assert_raises(ArgumentError) { output_records }
          assert_match(/\AInput category main: allowed_columns was removed in Rocket Job v8/, error.message)
        end

        it "raise with validate_rows, with which IOStreams would read the file with them" do
          error = assert_raises(ArgumentError) do
            upload(".csv", csv, validate_rows: true, required_columns: %w[name])
          end

          assert_match(/\Arequired_columns: was removed/, error.message)
        end

        describe "columns that no upload read" do
          before do
            job.input_category.columns = %w[name age extra]
          end

          it "raise before a file is read by them, validated or not" do
            [false, true].each do |validate_rows|
              error = assert_raises(ArgumentError) { upload(".csv", "Jack,21,x\n", validate_rows: validate_rows) }

              assert_includes error.message, "Input category main holds columns, which Rocket Job v8 never sets, " \
                                             "so a file cannot be uploaded into it without a schema. When Rocket " \
                                             "Job 7 uploaded a file into this category of a job that is still " \
                                             "running, upload the next file into a new job"
            end
            assert_equal 0, job.input.count
            assert_equal %w[name age extra], job.input_category.columns
          end

          it "raise before the lines written to a block are read by them" do
            assert_raises(ArgumentError) do
              job.upload do |records|
                records << "Jack,21,x"
              end
            end
            assert_equal 0, job.input.count
          end

          it "restore the file name of an upload that raises" do
            job.input_category.columns   = nil
            job.input_category.file_name = "a.csv"
            assert_raises(RuntimeError) do
              job.upload(file_name: "b.csv") { |_lines| raise("boom") }
            end

            assert_equal "a.csv", job.input_category.file_name.to_s
          end

          it "are not needed once they are cleared, since each slice holds the header row of its file" do
            job.input_category.columns = nil
            upload(".csv", csv)

            assert_nil job.input_category.columns
            assert_equal %w[Name Age Extra], job.input.first.records.header
          end
        end
      end

      describe "a format whose rows are Ruby objects" do
        it "uploads each Hash written to a block in the :hash format as it is" do
          job.input_category.format = :hash
          records                   = [{"name" => "Jack", "age" => 21}, {"name" => "Jill", "age" => 22}]

          assert_equal(2, job.upload { |io| records.each { |record| io << record } })

          assert_equal records, job.input.first.to_a
        end

        it "uploads each Array written to a block in the :array format, after the first, its header row" do
          job.input_category.format = :array
          rows                      = [%w[name age], ["Jack", 21]]

          assert_equal(1, job.upload { |io| rows.each { |row| io << row } })

          slice   = job.input.first
          records = []
          job.input_category.parse_records(slice.records) { |record| records << record }

          assert_equal %w[name age], slice.records.header
          assert_equal [["Jack", 21]], slice.to_a
          assert_equal [{"name" => "Jack", "age" => 21}], records
        end

        # The schema renders the values of these records when they are uploaded, and each slice keeps it, see
        # IOStreams::Slice#schema, so the workers read each value back from MongoDB as the type of its field: a duration
        # as an ActiveSupport::Duration and a date as a Date. A record whose values are all blank is kept. The classes are
        # compared too, since a Date equals the Time of its midnight, and a Duration its seconds.
        describe "read back from MongoDB" do
          let(:schema) do
            {
              "fields" => [
                {"name" => "name"},
                {"name" => "wait", "type" => "duration"},
                {"name" => "born", "type" => "date"}
              ]
            }
          end
          let(:expected) do
            [{"name" => "Jack", "wait" => 5.minutes, "born" => Date.new(2000, 1, 2)}, {"name" => nil, "wait" => nil, "born" => nil}]
          end

          # Returns [Array<Hash>] the class of each value of the supplied records.
          def classes(records)
            records.map { |record| record.transform_values(&:class) }
          end

          # Returns [Array] the records that the workers parse from the slices of the job saved in MongoDB.
          def parsed_records
            job.save!
            saved   = TabularJob.find(job.id)
            records = []
            saved.input.each { |slice| saved.input_category.parse_records(slice.records) { |record| records << record } }
            records
          end

          it "parses each Hash of the :hash format as the types of the fields of the schema" do
            job.input_category.format = :hash
            job.input_category.schema = schema

            job.upload do |io|
              io << {"name" => "Jack", "wait" => "PT5M", "born" => Date.new(2000, 1, 2)}
              io << {"name" => nil, "wait" => nil, "born" => nil}
            end

            records = parsed_records

            assert_equal expected, records
            assert_equal(classes(expected), classes(records))
          end

          it "parses each Array of the :array format by the header row of the schema, as the types of its fields" do
            job.input_category.format = :array
            job.input_category.schema = schema

            job.upload do |io|
              io << ["Jack", "PT5M", Date.new(2000, 1, 2)]
              io << [nil, nil, nil]
            end

            records = parsed_records

            assert_equal expected, records
            assert_equal(classes(expected), classes(records))
          end

          it "is processed by perform" do
            job.input_category.format = :hash
            job.input_category.schema = schema
            job.upload { |io| io << {"name" => "Jack", "wait" => "PT5M", "born" => Date.new(2000, 1, 2)} }

            assert_equal [expected.first], output_records
            assert_predicate job, :completed?, job.state
          end

          # Rocket Job 7 gave a Date of an uploaded Hash back as a Time, since MongoDB stores it as one.
          it "keeps a Date and a BigDecimal in fields without a type, or of the type any" do
            job.input_category.format = :hash
            job.input_category.schema = {"fields" => [{"name" => "born"}, {"name" => "balance", "type" => "any"}]}
            record                    = {"born" => Date.new(2000, 1, 2), "balance" => BigDecimal("12.5")}
            job.upload { |io| io << record }

            records = parsed_records

            assert_equal [record], records
            assert_equal(classes([record]), classes(records))
          end
        end
      end

      describe "a schema in place of the column options" do
        it "rejects a file without a required field, as required_columns did" do
          job.input_category.schema = {
            "fieldsMatch" => "partial",
            "fields"      => [{"name" => "name"}, {"name" => "zip", "constraints" => {"required" => true}}]
          }

          assert_raises(IOStreams::Errors::InvalidHeader) { upload(".csv", csv) }
          assert_equal 0, job.input.count
        end

        it "reads the keys of JSON that it lists, whatever their case, and skips the others" do
          job.input_category.format = :json
          job.input_category.schema = {
            "fieldsMatch" => "partial",
            "fields"      => [{"name" => "name"}, {"name" => "age", "type" => "integer"}]
          }
          upload(".json", json)

          assert_equal [{"name" => "Jack", "age" => 21}, {"name" => "Jill", "age" => 22}], output_records
        end
      end
    end
  end
end

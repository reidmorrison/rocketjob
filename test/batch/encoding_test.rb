require_relative "../test_helper"

module Batch
  # Text must reach MongoDB as UTF-8, since BSON strings are UTF-8, and come back out byte for byte.
  # Binary files are only copied, never stored as records.
  class EncodingTest < Minitest::Test
    # A fixed width file of a name in 10 characters, followed by a zip code in 5.
    NAME_ZIP_SCHEMA = {
      "fields" => [{"name" => "name", "type" => "string", "width" => 10}, {"name" => "zip", "type" => "string", "width" => 5}]
    }.freeze

    class EncodingJob < RocketJob::Job
      include RocketJob::Batch

      self.destroy_on_complete = false

      input_category slice_size: 2
      output_category

      def perform(record)
        record
      end
    end

    describe "Encoding" do
      let(:job) { EncodingJob.new }
      let(:utf8_lines) { ["José", "naïve café", "日本語", "emoji 🚀"] }
      let(:utf8_text) { utf8_lines.join("\n") + "\n" }

      after do
        job.cleanup!
      end

      def with_file(extension, data)
        IOStreams.temp_file("encoding_test", extension) do |path|
          ::File.binwrite(path.to_s, data)
          yield(IOStreams.path(path.to_s))
        end
      end

      def input_records
        job.input.collect(&:to_a).flatten
      end

      def process(job)
        job.save!
        job.perform_now
      end

      describe "#upload" do
        it "keeps UTF-8 text decoded with the encode stream" do
          with_file(".txt", utf8_text) do |path|
            assert_equal 4, job.upload(path.encoding("UTF-8"))
          end

          assert_equal utf8_lines, input_records
          assert(input_records.all? { |record| record.encoding == Encoding::UTF_8 })
        end

        it "keeps UTF-8 text in a compressed file" do
          IOStreams.temp_file("encoding_test", ".txt.gz") do |path|
            IOStreams.path(path.to_s).write(utf8_text)

            assert_equal 4, job.upload(IOStreams.path(path.to_s).encoding("UTF-8"))
          end

          assert_equal utf8_lines, input_records
        end

        it "reads UTF-8 text by default" do
          with_file(".txt", utf8_text) do |path|
            assert_equal 4, job.upload(path)
          end

          assert_equal utf8_lines, input_records
          assert(input_records.all? { |record| record.encoding == Encoding::UTF_8 })
        end

        it "removes a UTF-8 byte order mark" do
          with_file(".txt", "\xEF\xBB\xBF".b + utf8_text.b) do |path|
            assert_equal 4, job.upload(path)
          end

          assert_equal utf8_lines, input_records
        end

        it "converts text in the encoding set on the path to UTF-8" do
          with_file(".txt", "Jos\xE9\nZ\xFCrich\n".b) do |path|
            assert_equal 2, job.upload(path.encoding("Windows-1252:UTF-8"))
          end

          assert_equal %w[José Zürich], input_records
        end

        it "keeps UTF-8 records written with a block" do
          job.upload { |records| utf8_lines.each { |line| records << line } }

          assert_equal utf8_lines, input_records
        end

        %i[none compress encrypt].each do |serializer|
          it "names a record written with a block that is not valid UTF-8, and leaves no partial upload, with the #{serializer} serializer" do
            job.input_category.serializer = serializer
            records                       = ["first", "second", "third", "Jos\xE9", "fifth"]

            error = assert_raises(EncodingError) { job.upload { |io| records.each { |record| io << record } } }

            assert_includes error.message, "Cannot upload record 4,"
            assert_equal 0, job.input.count
          end
        end

        describe "the lines written with a block in a format" do
          before do
            job.input_category.format = :csv
          end

          def upload_lines(*lines)
            job.upload do |io|
              lines.each { |line| io << line }
            end
          end

          it "converts a line in another encoding to UTF-8" do
            upload_lines("name,city", "Jos\xE9,Z\xFCrich".dup.force_encoding("Windows-1252"))

            assert_equal ["José,Zürich"], input_records
            assert_equal Encoding::UTF_8, input_records.first.encoding
          end

          it "reads the bytes of a binary line as UTF-8" do
            upload_lines("name", "José".b)

            assert_equal ["José"], input_records
            assert_equal Encoding::UTF_8, input_records.first.encoding
          end

          it "removes characters that are not valid UTF-8 by default, as from a tabular file" do
            upload_lines("name,city", "Jos\xE9,Z\xFCrich", "Jos\xE9".b)

            assert_equal ["Jos,Zrich", "Jos"], input_records
          end

          it "replaces them with U+FFFD" do
            job.input_category.invalid_characters = :replace
            upload_lines("name,city", "Jos\xE9,Z\xFCrich")

            assert_equal ["Jos�,Z�rich"], input_records
          end

          it "raises, naming the byte offset and line of the first one, and leaves no partial upload" do
            job.input_category.invalid_characters = :raise
            lines                                 = ["name", "Jack", "Jill", "Joe", "Jos\xE9"]

            error = assert_raises(IOStreams::Errors::InvalidEncoding) { upload_lines(*lines) }

            assert_equal %("\\xE9" is not valid UTF-8 at byte offset 22 on line 5), error.message
            assert_equal 0, job.input.count
          end

          it "raises for a binary line that is not valid UTF-8" do
            job.input_category.invalid_characters = :raise

            error = assert_raises(IOStreams::Errors::InvalidEncoding) { upload_lines("name", "Jack", "Jos\xE9".b) }

            assert_equal 3, error.line_number
            assert_equal 0, job.input.count
          end

          it "numbers the header row as line 1" do
            job.input_category.invalid_characters = :raise

            error = assert_raises(IOStreams::Errors::InvalidEncoding) { upload_lines("nam\xE9") }

            assert_equal 1, error.line_number
          end

          it "numbers the lines of a format without a header row" do
            job.input_category.format             = :json
            job.input_category.invalid_characters = :raise

            error = assert_raises(IOStreams::Errors::InvalidEncoding) { upload_lines(%({"a":1}), %({"a":"\xE9"})) }

            assert_equal 2, error.line_number
          end

          it "removes non-printable characters, as from a tabular file" do
            upload_lines("name,note", "Jack,a\tb", "Jill,x\e[1my\e[0m")

            assert_equal ["Jack,ab", "Jill,x[1my[0m"], input_records
          end

          it "keeps the line endings within a quoted value" do
            upload_lines("name,note", %(Jack,"a\n\tb"))

            assert_equal [%(Jack,"a\nb")], input_records
          end

          it "reads a row of only non-printable characters as a blank row, as from a file" do
            upload_lines("name,note", "Jack,1", "\0", "Jill,2")
            block_records = input_records
            job.cleanup!

            with_file(".csv", "name,note\nJack,1\n\0\nJill,2\n") { |path| job.upload(path) }

            assert_equal input_records, block_records
            assert_equal 3, block_records.size
          end

          it "replaces non-printable characters with spaces in a fixed width format, so that the columns stay in place" do
            job.input_category.format = :fixed
            job.input_category.schema = NAME_ZIP_SCHEMA
            upload_lines("Ja\x01ck     12345")

            assert_equal ["Ja ck     12345"], input_records
          end

          it "raises in a fixed width format by default" do
            job.input_category.format = :fixed
            job.input_category.schema = NAME_ZIP_SCHEMA

            error = assert_raises(IOStreams::Errors::InvalidEncoding) { upload_lines("Jos\xE9      12345") }

            assert_equal 1, error.line_number
            assert_equal 0, job.input.count
          end
        end

        it "names a binary record within a hash" do
          error = assert_raises(EncodingError) do
            job.upload { |io| io << {"name" => "Jack"} << {"name" => "José".b} }
          end

          assert_includes error.message, "Cannot upload record 2,"
        end

        it "rejects text that is not UTF-8, and leaves no partial upload" do
          with_file(".txt", "first\nJos\xE9\n".b) do |path|
            assert_raises(Encoding::UndefinedConversionError) { job.upload(path) }
          end

          assert_equal 0, job.input.count
        end

        it "rejects a binary file, and leaves no partial upload" do
          with_file(".bin", (0..255).to_a.pack("C*")) do |path|
            assert_raises(Encoding::UndefinedConversionError) { job.upload(path) }
          end

          assert_equal 0, job.input.count
        end

        describe "csv" do
          before do
            job.input_category.format = :csv
          end

          it "removes non-printable characters" do
            with_file(".csv", "name,city\nJack\u0007,Paris\u0000\n") do |path|
              assert_equal 1, job.upload(path)
            end

            assert_equal %w[name city], job.input.first.records.header
            assert_equal ["Jack,Paris"], input_records
          end

          it "keeps UTF-8 characters" do
            with_file(".csv", "name,city\nJosé,Zürich\n日本,東京\n") do |path|
              assert_equal 2, job.upload(path)
            end

            assert_equal ["José,Zürich", "日本,東京"], input_records
          end

          it "removes a UTF-8 byte order mark before a quoted header" do
            with_file(".csv", "\xEF\xBB\xBF".b + "\"name\",\"city\"\n\"José\",\"Zürich\"\n".b) do |path|
              assert_equal 1, job.upload(path)
            end

            assert_equal %w[name city], job.input.first.records.header
            assert_equal ["\"José\",\"Zürich\""], input_records
          end

          it "removes non-ASCII characters when the path is set to US-ASCII" do
            with_file(".csv", "name,city\nJosé,Zürich\n") do |path|
              assert_equal 1, job.upload(path.encoding("US-ASCII"))
            end

            assert_equal ["Jos,Zrich"], input_records
          end

          it "converts text in the encoding set on the path to UTF-8" do
            with_file(".csv", "name,city\nJos\xE9,Z\xFCrich\n".b) do |path|
              assert_equal 1, job.upload(path.encoding("Windows-1252:UTF-8"))
            end

            assert_equal ["José,Zürich"], input_records
          end

          it "removes characters that are not valid UTF-8" do
            with_file(".csv", "name,city\nJos\xE9,Z\xFCrich\n".b) do |path|
              assert_equal 1, job.upload(path)
            end

            assert_equal ["Jos,Zrich"], input_records
            assert(input_records.all?(&:valid_encoding?))
          end
        end
      end

      describe "processing" do
        %i[none compress encrypt].each do |serializer|
          it "keeps UTF-8 records stored with the #{serializer} serializer" do
            job.input_category.serializer  = serializer
            job.output_category.serializer = serializer
            job.upload { |records| utf8_lines.each { |line| records << line } }

            process(job)

            assert_predicate job, :completed?
            assert_equal utf8_lines, job.output.collect(&:to_a).flatten
          end
        end
      end

      describe "#download" do
        before do
          job.output << utf8_lines[0, 2]
          job.output << utf8_lines[2, 2]
        end

        it "writes UTF-8 text" do
          IOStreams.temp_file("encoding_test", ".txt") do |path|
            assert_equal 4, job.download(path.to_s)
            data = ::File.binread(path.to_s)

            assert_equal utf8_text.b, data
          end
        end

        it "writes UTF-8 text to a compressed file" do
          IOStreams.temp_file("encoding_test", ".txt.gz") do |path|
            assert_equal 4, job.download(path.to_s)
            data = Zlib::GzipReader.open(path.to_s, &:read)

            assert_equal utf8_text.b, data.b
          end
        end

        it "writes UTF-8 text to a bzip2 output slice" do
          job.output_category.serializer = :bz2
          job.output.delete_all
          job.output << utf8_lines

          IOStreams.temp_file("encoding_test", ".txt.bz2") do |path|
            job.download(path.to_s)

            assert_equal utf8_text.b, IOStreams.path(path.to_s).stream(:bz2).read.b
          end
        end

        it "writes UTF-8 text with a header line" do
          IOStreams.temp_file("encoding_test", ".txt") do |path|
            job.download(path.to_s, header_line: "Ünïcode header")

            assert_equal "Ünïcode header\n#{utf8_text}".b, ::File.binread(path.to_s)
          end
        end
      end

      describe "#download fixed width" do
        before do
          job.output_category.format         = :fixed
          job.output_category.schema         = NAME_ZIP_SCHEMA
          job.output << ["José      12345", "Jack      54321"]
        end

        it "rejects a character that is not ASCII" do
          IOStreams.temp_file("encoding_test", ".txt") do |path|
            assert_raises(Encoding::UndefinedConversionError) { job.download(path.to_s) }
          end
        end

        it "writes the encoding set on the path, one byte per character" do
          IOStreams.temp_file("encoding_test", ".txt") do |path|
            job.download(IOStreams.path(path.to_s).encoding("ISO-8859-1"))
            lines = ::File.binread(path.to_s).lines

            assert_equal ["Jos\xE9      12345\n".b, "Jack      54321\n".b], lines
            assert(lines.all? { |line| line.bytesize == 16 })
          end
        end
      end

      describe "#download with a bz2 serializer" do
        before do
          job.output_category.serializer = :bz2
        end

        # Returns the text of the downloaded bzip2 file, as bytes.
        def download_bz2
          IOStreams.temp_file("encoding_test", ".txt.bz2") do |path|
            job.download(path.to_s)
            IOStreams.path(path.to_s).stream(:bz2).read.b
          end
        end

        def fixed_width
          job.output_category.format         = :fixed
          job.output_category.schema         = NAME_ZIP_SCHEMA
        end

        it "rejects a fixed width character that is not ASCII when the slice is written" do
          fixed_width

          assert_raises(Encoding::UndefinedConversionError) { job.output << ["José      12345"] }
        end

        it "writes fixed width in the output category's encoding, one byte per character" do
          fixed_width
          job.output_category.encoding = "ISO-8859-1"
          job.output << ["José      12345", "Jack      54321"]

          assert_equal "Jos\xE9      12345\nJack      54321\n".b, download_bz2
        end

        it "writes the header line in the output category's encoding" do
          job.output_category.format   = :csv
          job.output_category.schema   = {"fields" => [{"name" => "name"}, {"name" => "city"}]}
          job.output_category.encoding = "ISO-8859-1"
          job.output << ["José,Zürich"]

          assert_equal "name,city\nJos\xE9,Z\xFCrich\n".b, download_bz2
        end

        it "writes the header line of output written by the encrypted_bz2 serializer" do
          job.output_category.serializer = :encrypted_bz2
          job.output_category.format     = :csv
          job.output_category.schema     = {"fields" => [{"name" => "name"}, {"name" => "city"}]}
          job.output << ["Jack,Paris"]

          assert_equal "name,city\nJack,Paris\n".b, download_bz2
        end

        it "writes the output category's encoding when it changes after the output collection is created" do
          job.output_category.format = :csv
          job.output_category.schema = {"fields" => [{"name" => "name"}, {"name" => "city"}]}
          job.output.count
          job.output_category.encoding = "ISO-8859-1"
          job.output << ["José,Zürich"]

          assert_equal "name,city\nJos\xE9,Z\xFCrich\n".b, download_bz2
        end

        it "writes the records of a slice that a worker resumes in the output category's encoding" do
          job.output_category.encoding = "ISO-8859-1"
          input_slice                  = job.input.new(records: %w[José Zürich])
          job.output.insert(["José"], input_slice)

          # A new instance of the job, as a worker that resumes the slice loads.
          resumed = job.class.new(job.attributes.except("_id").merge(id: job.id))
          resumed.output.append(["Zürich"], input_slice)

          assert_equal "Jos\xE9\nZ\xFCrich\n".b, download_bz2
        end

        it "rejects an encoding set on the download path, since the slices are written in the category's" do
          job.output << ["Jack"]

          IOStreams.temp_file("encoding_test", ".txt.bz2") do |path|
            error = assert_raises(ArgumentError) { job.download(IOStreams.path(path.to_s).encoding("ISO-8859-1")) }

            assert_includes error.message, "output category's `encoding`"
          end
        end
      end

      describe "the category's encoding" do
        it "converts an uploaded file from the input category's encoding" do
          job.input_category.encoding = "Windows-1252"

          with_file(".txt", "Jos\xE9\nZ\xFCrich\n".b) do |path|
            assert_equal 2, job.upload(path.to_s)
          end

          assert_equal %w[José Zürich], input_records
        end

        it "converts a tabular file from the input category's encoding, instead of removing its characters" do
          job.input_category.format   = :csv
          job.input_category.encoding = "Windows-1252"

          with_file(".csv", "name,city\nJos\xE9,Z\xFCrich\n".b) do |path|
            assert_equal 1, job.upload(path.to_s)
          end

          assert_equal ["José,Zürich"], input_records
        end

        it "reads a spreadsheet as it is, since IOStreams makes the CSV text of its cells in UTF-8" do
          spreadsheet = IOStreams.path(File.dirname(__FILE__), "files", "accented_cell.xlsx")
          job.input_category.format   = :auto
          job.input_category.encoding = "Windows-1252"

          assert_equal 1, job.upload(spreadsheet)
          assert_equal [%(Café,data 2,"more\ndata")], input_records
        end

        it "reads the text of each row of a spreadsheet as it is in a category without a format" do
          spreadsheet = IOStreams.path(File.dirname(__FILE__), "files", "accented_cell.xlsx")
          job.input_category.encoding = "Windows-1252"

          assert_equal 2, job.upload(spreadsheet)
          assert_equal ["first column,second column,third column", %(Café,data 2,"more\ndata")], input_records
        end

        it "uses the encoding set on the path instead" do
          job.input_category.encoding = "Windows-1252"

          with_file(".txt", "José\n") do |path|
            assert_equal 1, job.upload(path.encoding("UTF-8"))
          end

          assert_equal ["José"], input_records
        end

        it "is kept with the job, so that a worker that uploads the category's file uses it" do
          with_file(".txt", "Jos\xE9\n".b) do |path|
            job.input_category.file_name = path.to_s
            job.input_category.encoding  = "Windows-1252"
            job.save!
            loaded = EncodingJob.find(job.id)

            assert_equal 1, loaded.upload
            assert_equal ["José"], loaded.input.collect(&:to_a).flatten
          end
        end

        it "converts a downloaded file to the output category's encoding" do
          job.output_category.encoding = "ISO-8859-1"
          job.output << %w[José Zürich]

          IOStreams.temp_file("encoding_test", ".txt") do |path|
            job.download(path.to_s)

            assert_equal "Jos\xE9\nZ\xFCrich\n".b, ::File.binread(path.to_s)
          end
        end

        it "writes fixed width in the output category's encoding, one byte per character" do
          job.output_category.format         = :fixed
          job.output_category.schema         = NAME_ZIP_SCHEMA
          job.output_category.encoding       = "ISO-8859-1"
          job.output << ["José      12345"]

          IOStreams.temp_file("encoding_test", ".txt") do |path|
            job.download(path.to_s)

            assert_equal "Jos\xE9      12345\n".b, ::File.binread(path.to_s)
          end
        end

        it "must be one encoding that Ruby knows" do
          category = job.input_category

          category.encoding = "Windows-1252:UTF-8"

          refute_predicate category, :valid?
          assert_includes category.errors[:encoding].first, "not a conversion"

          category.encoding = "Latin-9999"

          refute_predicate category, :valid?

          category.encoding = "IBM037"

          assert_predicate category, :valid?
        end

        it "can be UTF-8, the text that the records hold" do
          category = job.input_category

          %w[UTF-8 utf-8 CP65001].each do |name|
            category.encoding = name

            assert_predicate category, :valid?, category.errors.messages
          end
        end

        it "uploads and downloads UTF-8 text when it is UTF-8" do
          job.input_category.encoding  = "UTF-8"
          job.output_category.encoding = "UTF-8"

          with_file(".txt", utf8_text) do |path|
            assert_equal utf8_lines.size, job.upload(path.to_s)
          end

          assert_equal utf8_lines, input_records

          job.output << utf8_lines
          IOStreams.temp_file("encoding_test", ".txt") do |path|
            job.download(path.to_s)

            assert_equal utf8_text.b, ::File.binread(path.to_s)
          end
        end

        it "must be the encoding of the text in a file" do
          category = job.output_category

          {
            "locale"   => "default encoding of the process",
            "external" => "default encoding of the process",
            "BINARY"   => "is bytes",
            "UTF-16"   => "UTF-16LE",
            "UTF-32"   => "UTF-32LE",
            "UTF-7"    => "cannot convert"
          }.each_pair do |name, message|
            category.encoding = name

            refute_predicate category, :valid?, name
            assert_includes category.errors[:encoding].first, message
          end

          category.encoding = "UTF-16LE"

          assert_predicate category, :valid?
        end
      end

      describe "the input category's invalid_characters" do
        let(:windows_1252_csv) { "name,city\nJos\xE9,Z\xFCrich\n".b }

        before do
          job.input_category.format = :csv
        end

        def upload_csv(data, path_encoding: nil)
          with_file(".csv", data) do |path|
            path = path.encoding(**path_encoding) if path_encoding
            job.upload(path)
          end
        end

        it "removes them from a tabular file by default" do
          upload_csv(windows_1252_csv)

          assert_equal ["Jos,Zrich"], input_records
        end

        it "replaces them with U+FFFD" do
          job.input_category.invalid_characters = :replace
          upload_csv(windows_1252_csv)

          assert_equal ["Jos�,Z�rich"], input_records
        end

        it "raises, naming the line of the first one, and uploads nothing" do
          job.input_category.invalid_characters = :raise

          error = assert_raises(IOStreams::Errors::InvalidEncoding) { upload_csv(windows_1252_csv) }

          assert_equal 2, error.line_number
          assert_equal 0, job.input.count
        end

        it "raises for a line by default, and removes them when requested" do
          job.input_category.format = nil
          assert_raises(IOStreams::Errors::InvalidEncoding) { upload_csv("Jos\xE9\n".b) }

          job.input_category.invalid_characters = :remove
          upload_csv("Jos\xE9\n".b)

          assert_equal ["Jos"], input_records
        end

        it "uses the replace: set on the path instead" do
          job.input_category.invalid_characters = :raise
          upload_csv(windows_1252_csv, path_encoding: {replace: "?"})

          assert_equal ["Jos?,Z?rich"], input_records
        end

        it "must be :remove, :replace or :raise" do
          job.input_category.invalid_characters = :ignore

          refute_predicate job.input_category, :valid?
        end
      end

      describe RocketJob::Jobs::CopyFileJob do
        it "copies a binary file byte for byte" do
          data = (0..255).to_a.pack("C*") * 300

          with_file(".bin", data) do |source|
            IOStreams.temp_file("encoding_test", ".bin") do |target|
              RocketJob::Jobs::CopyFileJob.new(source_url: source.to_s, target_url: target.to_s).perform_now

              assert_equal data, ::File.binread(target.to_s)
            end
          end
        end

        it "copies a UTF-8 file with a byte order mark byte for byte" do
          data = "\xEF\xBB\xBF".b + utf8_text.b

          with_file(".csv", data) do |source|
            IOStreams.temp_file("encoding_test", ".csv") do |target|
              RocketJob::Jobs::CopyFileJob.new(source_url: source.to_s, target_url: target.to_s).perform_now

              assert_equal data, ::File.binread(target.to_s)
            end
          end
        end

        # Returns the bytes of the target file, after copying the supplied data with the supplied job arguments.
        def copy(data, extension: ".csv", **args)
          with_file(".csv", data) do |source|
            IOStreams.temp_file("encoding_test", extension) do |target|
              RocketJob::Jobs::CopyFileJob.new(source_url: source.to_s, target_url: target.to_s, **args).perform_now
              # Decompressed by the streams in the target's name, such as .gz.
              IOStreams.path(target.to_s).encoding("BINARY").read
            end
          end
        end

        it "converts the text from the source encoding to UTF-8" do
          assert_equal "José,Zürich\n".b, copy("Jos\xE9,Z\xFCrich\n".b, source_encoding: "Windows-1252")
        end

        it "converts UTF-8 text to the target encoding" do
          assert_equal "Jos\xE9,Z\xFCrich\n".b, copy("José,Zürich\n", target_encoding: "ISO-8859-1")
        end

        it "converts the text through the target's streams" do
          data = copy("Jos\xE9\n".b, extension: ".csv.gz", source_encoding: "Windows-1252", target_streams: {gz: {}})

          assert_equal "José\n".b, data
        end

        it "decompresses and compresses a .gz file by its name while converting its text" do
          IOStreams.temp_file("encoding_test", ".csv.gz") do |source|
            IOStreams.path(source.to_s).encoding("BINARY").write("Jos\xE9,Z\xFCrich\n".b)

            IOStreams.temp_file("encoding_test", ".csv.gz") do |target|
              RocketJob::Jobs::CopyFileJob.new(
                source_url: source.to_s, source_encoding: "Windows-1252", target_url: target.to_s
              ).perform_now

              assert_equal "José,Zürich\n".b, IOStreams.path(target.to_s).encoding("BINARY").read
            end
          end
        end

        it "copies a .gz file byte for byte when it does not convert its text" do
          IOStreams.temp_file("encoding_test", ".csv.gz") do |source|
            IOStreams.path(source.to_s).write("José\n")
            data = ::File.binread(source.to_s)

            IOStreams.temp_file("encoding_test", ".csv.gz") do |target|
              RocketJob::Jobs::CopyFileJob.new(source_url: source.to_s, target_url: target.to_s).perform_now

              assert_equal data, ::File.binread(target.to_s)
            end
          end
        end

        it "applies the streams after the none stream" do
          IOStreams.temp_file("encoding_test", ".csv.gz") do |compressed|
            IOStreams.path(compressed.to_s).write("José\n")

            with_file(".bin", ::File.binread(compressed.to_s)) do |source|
              IOStreams.temp_file("encoding_test", ".csv") do |target|
                RocketJob::Jobs::CopyFileJob.new(
                  source_url: source.to_s, source_streams: {none: nil, gz: {}}, target_url: target.to_s
                ).perform_now

                assert_equal "José\n".b, ::File.binread(target.to_s)
              end
            end
          end
        end

        it "must be one encoding that Ruby knows" do
          job = RocketJob::Jobs::CopyFileJob.new(source_url: "a.csv", target_url: "b.csv", target_encoding: "Latin-9999")

          refute_predicate job, :valid?
          assert_includes job.errors[:target_encoding].first, "Latin-9999"
        end
      end
    end
  end
end

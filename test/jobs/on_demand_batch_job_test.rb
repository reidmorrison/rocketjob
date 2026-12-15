require_relative "../test_helper"

module Jobs
  class OnDemandBatchJobTest < Minitest::Test
    describe RocketJob::Jobs::OnDemandBatchJob do
      describe "#valid?" do
        it "code is parsable" do
          job = RocketJob::Jobs::OnDemandBatchJob.new(code: "row")

          assert_predicate job, :valid?
        end

        it "code is not parsable" do
          job = RocketJob::Jobs::OnDemandBatchJob.new(code: "{oh no")

          refute_predicate job, :valid?
        end

        it "before_code is parsable" do
          job = RocketJob::Jobs::OnDemandBatchJob.new(code: "row", before_code: "true")

          assert_predicate job, :valid?
        end

        it "before_code is not parsable" do
          job = RocketJob::Jobs::OnDemandBatchJob.new(code: "row", before_code: "{oh no")

          refute_predicate job, :valid?
        end

        it "before_code is parsable in the encoding that its magic comment names, as it runs" do
          before_code = "# encoding: ascii-8bit\n@pattern = /\\xff/"
          job         = RocketJob::Jobs::OnDemandBatchJob.new(code: "row", before_code: before_code)

          assert_predicate job, :valid?, -> { job.errors.messages.ai }
          assert_equal Encoding::BINARY, Object.new.instance_eval(before_code).encoding
        end

        it "before_code is parsable after a byte order mark, which Ruby skips as it runs the code" do
          before_code = "\uFEFFdef helper; end"
          job         = RocketJob::Jobs::OnDemandBatchJob.new(code: "row", before_code: before_code)

          assert_predicate job, :valid?, -> { job.errors.messages.ai }
          assert_equal :helper, Object.new.instance_eval(before_code)
          assert_nil RocketJob::Jobs::RubySyntax.error(before_code)
        end

        it "checks the before_code in UTF-8, as the server runs it once MongoDB returns it, also when it was read as binary" do
          job = RocketJob::Jobs::OnDemandBatchJob.new(code: "row", before_code: "@pattern = /[\\x80-\\xff]/".b)

          refute_predicate job, :valid?
          assert_match(/\AFailed to parse :before_code, .*invalid multibyte escape/, job.errors[:before_code].first)
        end

        it "names a before_code that cannot be converted to UTF-8, as MongoDB stores it, rather than raise" do
          job = RocketJob::Jobs::OnDemandBatchJob.new(code: "row", before_code: "name = 'caf\xC3\xA9'".b)

          refute_predicate job, :valid?
          assert_equal ["Failed to parse :before_code, \"\\xC3\" from ASCII-8BIT to UTF-8"], job.errors[:before_code]
        end

        it "names a before_code that is not valid UTF-8, also only in a comment, as MongoDB stores it, rather than raise" do
          job = RocketJob::Jobs::OnDemandBatchJob.new(code: "row", before_code: "# R\xE9cup\xE8re les lignes\ntrue")

          refute_predicate job, :valid?
          assert_equal ["Failed to parse :before_code, invalid byte sequence in UTF-8"], job.errors[:before_code]
        end

        it "checks code in another encoding once converted to UTF-8, as MongoDB stores it, rather than raise" do
          job = RocketJob::Jobs::OnDemandBatchJob.new(code: "row".encode(Encoding::UTF_16LE))

          assert_predicate job, :valid?, -> { job.errors.messages.ai }
        end

        it "names an encoding that Ruby does not know, in the magic comment of the before_code, rather than raise" do
          job = RocketJob::Jobs::OnDemandBatchJob.new(code: "row", before_code: "# encoding: foo\ntrue")

          refute_predicate job, :valid?
          assert_match(/\AFailed to parse :before_code, unknown encoding name: foo/, job.errors[:before_code].first)
        end

        it "after_code is parsable" do
          job = RocketJob::Jobs::OnDemandBatchJob.new(code: "row", after_code: "true")

          assert_predicate job, :valid?
        end

        it "after_code is not parsable" do
          job = RocketJob::Jobs::OnDemandBatchJob.new(code: "row", after_code: "{oh no")

          refute_predicate job, :valid?
        end

        %i[code before_code after_code].each do |field|
          it "does not run the #{field}, which can end a method that it is loaded into" do
            Dir.mktmpdir do |dir|
              file_name = File.join(dir, "ran.txt")
              job       = RocketJob::Jobs::OnDemandBatchJob.new(code: "row")
              job.public_send("#{field}=", "end\nFile.write(#{file_name.inspect}, 'ran')\ndef again")
              job.valid?

              refute_path_exists file_name
            end
          end
        end

        it "checks the before_code and the after_code as they run, rather than as the body of a method" do
          job = RocketJob::Jobs::OnDemandBatchJob.new(code: "row", before_code: "end\ndef again", after_code: "class Report; end")

          refute_predicate job, :valid?
          assert_empty job.errors[:after_code]
          assert_equal 1, job.errors[:before_code].size
          assert_match(/\AFailed to parse :before_code, syntax error, unexpected .end' \(line 1\)\z/, job.errors[:before_code].first)
        end

        it "names an embedded document without its end on the last line of the before_code, which JRuby's Ripper fails to read" do
          job = RocketJob::Jobs::OnDemandBatchJob.new(code: "row", before_code: "true\n=begin")

          refute_predicate job, :valid?
          assert_equal ["Failed to parse :before_code, embedded document meets end of file (line 2)"], job.errors[:before_code]
        end

        {
          "x = 1\n@ = 1"    => /.@' without identifiers is not allowed as an instance variable name \(line 2\)\z/,
          "x = 1\nx = ?\\x" => /invalid hex escape.* \(line 2\)\z/
        }.each_pair do |before_code, message|
          it "names the syntax error of #{before_code.inspect}, which JRuby's Ripper fails to read" do
            job = RocketJob::Jobs::OnDemandBatchJob.new(code: "row", before_code: before_code)

            refute_predicate job, :valid?
            assert_equal 1, job.errors[:before_code].size
            assert_match(/\AFailed to parse :before_code, /, job.errors[:before_code].first)
            assert_match(message, job.errors[:before_code].first)
          end
        end

        it "names the line of a next outside of a block in the before_code, also when Ruby finds another error after it" do
          job = RocketJob::Jobs::OnDemandBatchJob.new(code: "row", before_code: "next\nfoo(")

          refute_predicate job, :valid?
          assert_equal 1, job.errors[:before_code].size
          # MRI 3.4 and later report the next first, while MRI 3.2 and JRuby report it only once they compile the code.
          assert_match(
            /\AFailed to parse :before_code, (Invalid next.* \(line 1\)|syntax error, .* \(line 2\))\z/,
            job.errors[:before_code].first
          )
        end

        it "names the unfinished line of after_code that ends with blank lines, rather than the last blank line" do
          job = RocketJob::Jobs::OnDemandBatchJob.new(code: "row", after_code: "x = 1\n\nif x\n\n\n")

          refute_predicate job, :valid?
          assert_equal 1, job.errors[:after_code].size
          assert_match(/\AFailed to parse :after_code, syntax error, .* \(line 3\)\z/, job.errors[:after_code].first)
        end

        it "names a backslash at the end of the before_code, which only a newline after it would make valid" do
          job = RocketJob::Jobs::OnDemandBatchJob.new(code: "row", before_code: "x = 1 \\")

          refute_predicate job, :valid?
          assert_match(/\AFailed to parse :before_code, .* \(line 1\)\z/, job.errors[:before_code].first)
        end

        it "names a next in the before_code, outside of a block, which cannot run" do
          job = RocketJob::Jobs::OnDemandBatchJob.new(code: "row", before_code: "next")

          refute_predicate job, :valid?
          assert_match(/\AFailed to parse :before_code, /, job.errors[:before_code].first)
        end

        it "accepts code that calls a method with the name of a local variable of the validation, such as `code /2/`" do
          job = RocketJob::Jobs::OnDemandBatchJob.new(code: "row", before_code: "code /2/\nsource /2/", after_code: "e /2/")

          assert_predicate job, :valid?, -> { job.errors.messages.ai }
        end

        it "names the syntax error in the code and its line" do
          job = RocketJob::Jobs::OnDemandBatchJob.new(code: "x = row\nputs(x,,2)\nx")

          refute_predicate job, :valid?
          assert_equal 1, job.errors[:code].size
          assert_match(/\AFailed to parse :code, syntax error, unexpected ','.* \(line 2\)\z/, job.errors[:code].first)
        end

        it "names the last line of code whose last line is unfinished, rather than the end that the job adds after it" do
          job = RocketJob::Jobs::OnDemandBatchJob.new(code: "x = row\nif x")

          refute_predicate job, :valid?
          assert_equal 1, job.errors[:code].size
          assert_match(/\AFailed to parse :code, syntax error, unexpected end-of-(input|file)\b.* \(line 2\)\z/, job.errors[:code].first)
        end

        it "names the error of unfinished code as the job reads it, in #perform, where `row` is its argument" do
          job = RocketJob::Jobs::OnDemandBatchJob.new(code: "z = row ?x : 1\nif z")

          refute_predicate job, :valid?
          assert_equal 1, job.errors[:code].size
          assert_match(/\AFailed to parse :code, syntax error, unexpected end-of-(input|file)\b.* \(line 2\)\z/, job.errors[:code].first)
        end
      end

      describe "#perform" do
        it "runs code" do
          job = RocketJob::Jobs::OnDemandBatchJob.new(code: "row + 1")
          job.add_output_category
          job.upload do |stream|
            stream << 1
            stream << 2
            stream << 3
          end
          job.perform_now

          assert_predicate job, :completed?, -> { job.ai }
          assert_equal 1, job.output.count
          assert_equal [2, 3, 4], job.output.first.to_a
          job.cleanup!
        end

        it "runs before code" do
          before_code = <<~CODE
            upload do |stream|
              stream << 1
              stream << 2
              stream << 3
            end
          CODE
          job = RocketJob::Jobs::OnDemandBatchJob.new(
            before_code: before_code,
            code:        "row + 1"
          )
          job.add_output_category
          job.perform_now

          assert_predicate job, :completed?, -> { job.ai }
          assert_equal 1, job.output.count
          assert_equal [2, 3, 4], job.output.first.to_a
          job.cleanup!
        end

        it "runs after code" do
          before_code = <<~CODE
            upload do |stream|
              stream << 1
              stream << 2
              stream << 3
            end
          CODE
          after_code = <<~CODE
            statistics['after'] = 413
          CODE
          job = RocketJob::Jobs::OnDemandBatchJob.new(
            before_code: before_code,
            after_code:  after_code,
            code:        "row + 1"
          )
          job.add_output_category
          job.perform_now

          assert_predicate job, :completed?, -> { job.ai }
          assert_equal 1, job.output.count
          assert_equal [2, 3, 4], job.output.first.to_a
          job.cleanup!

          assert_equal 413, job.statistics["after"]
        end

        it "runs the before code and the after code as it checked them, in UTF-8, also when assigned in another encoding" do
          job = RocketJob::Jobs::OnDemandBatchJob.new(
            before_code: "upload do |stream|\n  stream << 1\nend".encode(Encoding::UTF_16LE),
            after_code:  "statistics['after'] = 413".encode(Encoding::UTF_16LE),
            code:        "row + 1"
          )
          job.add_output_category
          job.perform_now

          assert_predicate job, :completed?, -> { job.ai }
          assert_equal [2], job.output.first.to_a
          assert_equal 413, job.statistics["after"]
          job.cleanup!
        end

        it "runs code that starts with a byte order mark, which would otherwise start the first name in the method" do
          job = RocketJob::Jobs::OnDemandBatchJob.new(code: "\uFEFFrow + 1")
          job.add_output_category
          job.upload do |stream|
            stream << 1
          end
          job.perform_now

          assert_predicate job, :completed?, -> { job.ai }
          assert_equal [2], job.output.first.to_a
          job.cleanup!
        end
      end

      describe "#as_document" do
        let :job do
          before_code = <<~CODE
            upload(RocketJob::Job.all)
          CODE

          after_code = <<~CODE
            cleanup!
          CODE

          code = <<~CODE
            job = RocketJob::Job.find(row)
            statistics_inc(job.class.name)
          CODE

          RocketJob::Jobs::OnDemandBatchJob.new(
            code:                code,
            before_code:         before_code,
            destroy_on_complete: false,
            slice_size:          5,
            description:         "Job to reproduce multiple main input categories",
            after_code:          after_code
          )
        end

        it "has 1 input category" do
          assert_equal 1, job.input_categories.size
          assert_equal :main, job.input_categories.first.name
        end

        it "retains input category" do
          assert h = job.as_document
          assert_equal 1, h["input_categories"].size, -> { h.ai }
          assert_equal "main", h["input_categories"].first["name"], -> { h.ai }
        end
      end
    end
  end
end

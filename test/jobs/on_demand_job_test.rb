require_relative "../test_helper"

module Jobs
  class OnDemandJobTest < Minitest::Test
    describe RocketJob::Jobs::OnDemandJob do
      before do
        RocketJob::Jobs::OnDemandJob.delete_all
      end

      describe "#valid?" do
        it "does not run the code, which can end the method that it is loaded into" do
          Dir.mktmpdir do |dir|
            file_name = File.join(dir, "ran.txt")
            job       = RocketJob::Jobs::OnDemandJob.new(code: "end\nFile.write(#{file_name.inspect}, 'ran')\ndef again")

            assert_predicate job, :valid?
            refute_path_exists file_name
          end
        end

        it "names the syntax error in the code and its line" do
          job = RocketJob::Jobs::OnDemandJob.new(code: "x = 1\nputs(x,,2)\nx")

          refute_predicate job, :valid?
          assert_equal 1, job.errors[:code].size
          assert_match(/\AFailed to parse :code, syntax error, unexpected ','.* \(line 2\)\z/, job.errors[:code].first)
        end

        it "names the last line of code whose last line is unfinished, rather than the end that the job adds after it" do
          job = RocketJob::Jobs::OnDemandJob.new(code: "x = 1\nif x")

          refute_predicate job, :valid?
          assert_equal 1, job.errors[:code].size
          assert_match(/\AFailed to parse :code, syntax error, unexpected end-of-(input|file)\b.* \(line 2\)\z/, job.errors[:code].first)
        end

        it "names the last line of unfinished code that ends with a newline" do
          job = RocketJob::Jobs::OnDemandJob.new(code: "x = [1,\n  2,\n")

          refute_predicate job, :valid?
          assert_equal 1, job.errors[:code].size
          assert_match(/\AFailed to parse :code, syntax error, .* \(line 2\)\z/, job.errors[:code].first)
        end

        it "names the last line of code with an end too many, which closes the method before the end that the job adds" do
          job = RocketJob::Jobs::OnDemandJob.new(code: "x = 1\nend")

          refute_predicate job, :valid?
          assert_equal 1, job.errors[:code].size
          # Ruby 3.3 quotes the token as `end'.
          assert_match(/\AFailed to parse :code, syntax error, unexpected [`']end' \(line 2\)\z/, job.errors[:code].first)
        end

        it "names the error of unfinished code as the job reads it, in #perform, where it can yield" do
          job = RocketJob::Jobs::OnDemandJob.new(code: "x = 1\nyield\nif x")

          refute_predicate job, :valid?
          assert_equal 1, job.errors[:code].size
          assert_match(/\AFailed to parse :code, syntax error, unexpected end-of-(input|file)\b.* \(line 3\)\z/, job.errors[:code].first)
        end

        it "names an embedded document without its end on the last line of the code" do
          job = RocketJob::Jobs::OnDemandJob.new(code: "puts 1\n=begin")

          refute_predicate job, :valid?
          assert_equal ["Failed to parse :code, embedded document meets end of file (line 2)"], job.errors[:code]
        end

        it "names the line of a break that Ruby finds once the method ends, rather than the end that the job adds" do
          job = RocketJob::Jobs::OnDemandJob.new(code: "break\nx = 1")

          refute_predicate job, :valid?
          assert_equal 1, job.errors[:code].size
          assert_match(/\AFailed to parse :code, Invalid break.* \(line 1\)\z/, job.errors[:code].first)
        end

        it "names the line of a break in code that ends the method itself, or on MRI 3.3 the line of that end" do
          job = RocketJob::Jobs::OnDemandJob.new(code: "x = 1\nbreak\nend")

          refute_predicate job, :valid?
          # MRI 3.3 compiles with parse.y, which finds the end that the job adds after the code first, see
          # RocketJob::Jobs::RubySyntax.error.
          line = RUBY_ENGINE == "ruby" && Gem::Version.new(RUBY_VERSION) < Gem::Version.new("3.4") ? 3 : 2

          assert_match(/\AFailed to parse :code, Invalid break.* \(line #{line}\)\z/, job.errors[:code].first)
        end

        it "names a line of the error that it describes, also when Ruby finds another error first" do
          job = RocketJob::Jobs::OnDemandJob.new(code: "x = 1\nretry\nif x")

          refute_predicate job, :valid?
          assert_equal 1, job.errors[:code].size
          # MRI reports the retry outside of a rescue first, while JRuby reports it only once it compiles the code.
          assert_match(
            /\AFailed to parse :code, (Invalid retry.* \(line 2\)|syntax error, unexpected end-of-(input|file)\b.* \(line 3\))\z/,
            job.errors[:code].first
          )
        end

        it "names the unfinished line of code that ends with blank lines, rather than the last blank line" do
          job = RocketJob::Jobs::OnDemandJob.new(code: "x = 1\n\nif x\n\n\n")

          refute_predicate job, :valid?
          assert_equal 1, job.errors[:code].size
          assert_match(/\AFailed to parse :code, syntax error, .* \(line 3\)\z/, job.errors[:code].first)
        end

        %w[break next retry].each do |statement|
          it "names a #{statement} outside of a block or a rescue, which cannot run" do
            job = RocketJob::Jobs::OnDemandJob.new(code: "x = 1\n#{statement}")

            refute_predicate job, :valid?
            assert_match(/\AFailed to parse :code, Invalid #{statement}/, job.errors[:code].first)
          end
        end

        it "names an error that only compiling the code finds, such as a break that JRuby's Ripper accepts" do
          job = RocketJob::Jobs::OnDemandJob.new(code: "x = 1\nbreak")
          # As JRuby's Ripper parses it.
          RocketJob::Jobs::RubySyntax.stub_any_instance(:error?, false) do
            refute_predicate job, :valid?
          end

          assert_equal 1, job.errors[:code].size
          assert_match(/\AFailed to parse :code, \S.* \(line 2\)\z/, job.errors[:code].first)
        end

        it "names code that cannot be converted to UTF-8, as MongoDB stores it, rather than raise once it is saved" do
          job = RocketJob::Jobs::OnDemandJob.new(code: "name = 'caf\xC3\xA9'".b)

          refute_predicate job, :valid?
          assert_equal ["Failed to parse :code, \"\\xC3\" from ASCII-8BIT to UTF-8"], job.errors[:code]
        end

        it "checks code in another encoding once converted to UTF-8, as MongoDB stores it, and runs it" do
          job = RocketJob::Jobs::OnDemandJob.new(code: "data['result'] = 1".encode(Encoding::UTF_16LE))

          assert_predicate job, :valid?, -> { job.errors.messages.ai }
          job.perform_now

          assert_equal 1, job.data["result"]
        end

        it "runs code that starts with a byte order mark, which would otherwise start the first name in the method" do
          job = RocketJob::Jobs::OnDemandJob.new(code: "\uFEFFdata['result'] = 1")

          assert_predicate job, :valid?, -> { job.errors.messages.ai }
          job.perform_now

          assert_equal 1, job.data["result"]
        end
      end

      describe "#perform" do
        it "hello world" do
          code = <<~CODE
            logger.info 'Hello World'
          CODE

          job = RocketJob::Jobs::OnDemandJob.new(code: code)
          job.perform_now
        end

        it "retain output" do
          code = <<~CODE
            data["result"] = "h" * 24
          CODE

          job = RocketJob::Jobs::OnDemandJob.new(code: code)
          job.perform_now

          assert_equal "h" * 24, job.data["result"]
        end

        it "accepts input data" do
          code = <<~CODE
            data["result"] = data["a"] * data["b"]
          CODE

          job = RocketJob::Jobs::OnDemandJob.new(
            code: code,
            data: {"a" => 10, "b" => 2}
          )
          job.perform_now

          assert_equal 20, job.data["result"]
        end

        it "validates code" do
          code = <<~CODE
            def bad code
          CODE

          job = RocketJob::Jobs::OnDemandJob.new(code: code)

          refute_predicate job, :valid?
          assert_raises ::Mongoid::Errors::Validations do
            job.perform_now
          end
        end
      end
    end
  end
end

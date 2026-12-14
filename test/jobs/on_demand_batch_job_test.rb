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

        it "names the syntax error in the code and its line" do
          job = RocketJob::Jobs::OnDemandBatchJob.new(code: "x = row\nputs(x,,2)\nx")

          refute_predicate job, :valid?
          assert_equal 1, job.errors[:code].size
          assert_match(/\AFailed to parse :code, syntax error, unexpected ','.* \(line 2\)\z/, job.errors[:code].first)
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

require_relative "../test_helper"

module Batch
  # How the results of #perform are written in the format of an output category, see Category::Output#output_records,
  # and downloaded.
  class TabularOutputTest < Minitest::Test
    class CsvJob < RocketJob::Job
      include RocketJob::Batch

      self.destroy_on_complete = false

      output_category format: :csv,
                      schema: {"fields" => [{"name" => "name"}, {"name" => "age", "type" => "integer"}]}

      def perform(record)
        record
      end
    end

    # Writes its rows in the format of the output category's file name, otherwise CSV.
    class AutoJob < RocketJob::Job
      include RocketJob::Batch

      self.destroy_on_complete = false

      output_category format: :auto,
                      schema: {"fields" => [{"name" => "name"}, {"name" => "age", "type" => "integer"}]}

      def perform(record)
        record
      end
    end

    describe "Tabular output in the format of its file name" do
      let(:job) { AutoJob.new }

      after do
        job.cleanup!
      end

      def run_job
        job.upload_slice([{"name" => "Jack", "age" => 21}])
        job.save!
        job.perform_now
      end

      it "downloads into a file of the format of the file_name that it had while the job ran" do
        IOStreams.temp_file("people", ".psv") do |path|
          job.output_category.file_name = path.to_s
          run_job
          job.download

          assert_equal "name|age\nJack|21\n", path.read
        end
      end

      it "raises when downloading into a file of another format than its rows were written in, before writing it" do
        run_job

        IOStreams.temp_file("people", ".psv") do |path|
          error = assert_raises(ArgumentError) { job.download(path.to_s) }
          assert_equal "Output category main: its rows were written in the csv format, so they cannot be downloaded in " \
                       "the psv format: set the output category's file_name before the job runs, or download into a csv " \
                       "file", error.message
          refute_path_exists path.to_s
        end
      end

      it "says to set the format back when the rows were written in a format that the category set" do
        job.output_category.format = :csv
        run_job
        job.output_category.format = :psv

        error = assert_raises(ArgumentError) { job.download(StringIO.new) }
        assert_equal "Output category main: its rows were written in the csv format, so they cannot be downloaded in " \
                     "the psv format: set the output category's format back to :csv", error.message
      end

      it "keeps the file_name it had when a download raises for the format of its file" do
        IOStreams.temp_file("people", ".csv") do |csv_path|
          job.output_category.file_name = csv_path.to_s
          run_job

          IOStreams.temp_file("people", ".psv") do |psv_path|
            assert_raises(ArgumentError) { job.download(psv_path.to_s) }
          end

          assert_equal csv_path.to_s, job.output_category.file_name.to_s
          job.download

          assert_equal "name,age\nJack,21\n", csv_path.read
        end
      end

      it "keeps no file_name when a download raises for the format of its file" do
        run_job

        IOStreams.temp_file("people", ".psv") do |path|
          assert_raises(ArgumentError) { job.download(path.to_s) }
        end

        assert_nil job.output_category.file_name
        io = StringIO.new
        job.download(io)

        assert_equal "name,age\nJack,21\n", io.string
      end
    end

    describe "Tabular output" do
      let(:job) { CsvJob.new }

      after do
        job.cleanup!
      end

      def run_job(records)
        job.upload_slice(records)
        job.save!
        job.perform_now
      end

      def downloaded
        io = StringIO.new
        job.download(IOStreams.stream(io).file_name("people.csv"))
        io.string
      end

      it "writes the Hashes that #perform returns as the rows of the file, after its header row" do
        run_job([{"age" => 21, "name" => "Jack"}, {"name" => "J,ill", "age" => 22}])

        assert_equal "name,age\nJack,21\n\"J,ill\",22\n", downloaded
      end

      it "writes the Arrays that #perform returns by the position of the fields" do
        run_job([["Jack", 21]])

        assert_equal "name,age\nJack,21\n", downloaded
      end

      it "writes the header row of a file without rows" do
        job.output_category.nils = false
        job.define_singleton_method(:perform) { |_record| nil }
        run_job([{"name" => "Jack", "age" => 21}])

        assert_equal "name,age\n", downloaded
      end

      it "yields the header row and each row to a block" do
        run_job([{"name" => "Jack", "age" => 21}])
        lines = []
        job.download { |line| lines << line }

        assert_equal ["name,age", "Jack,21"], lines
      end

      it "points the failed slice at the record whose result cannot be written, keeping the results before it" do
        job.upload_slice([{"name" => "Jack", "age" => 21}, {"name" => "Jill", "oops" => 1}, {"name" => "Bo", "age" => 3}])
        job.save!

        assert_raises(IOStreams::Errors::InvalidHeader) { job.perform_now }
        assert_equal 2, job.input.failed.first.processing_at_record
        assert_equal ["Jack,21"], job.output.first.to_a
      end

      it "raises for a String, which a format writes from values" do
        error = assert_raises(ArgumentError) { run_job(["Jack,21"]) }

        assert_includes error.message, "must return a Hash or an Array"
      end

      it "drops the results that a record wrote before one that could not be written, since it runs again" do
        job.upload_slice([{"name" => "Jack", "age" => 21}])
        job.save!
        slice = job.input.first
        results = RocketJob::Batch::Results.new
        results << RocketJob::Batch::Result.new(:main, {"name" => "Jack", "age" => 21})
        results << RocketJob::Batch::Result.new(:main, {"name" => "Jill", "oops" => 1})

        assert_raises(IOStreams::Errors::InvalidHeader) do
          RocketJob::Sliced::Writer::Output.collect(job, input_slice: slice) { |writer| writer << results }
        end
        assert_empty job.output.first.to_a
      end

      it "raises at the first result of a retry under another header row than an earlier attempt wrote" do
        job.upload_slice([{"name" => "Jack", "age" => 21}])
        job.save!
        slice = job.input.first
        RocketJob::Sliced::Writer::Output.collect(job, input_slice: slice) { |writer| writer << {"name" => "Jack", "age" => 21} }
        job.output_category.schema = {"fields" => [{"name" => "age"}, {"name" => "name"}]}

        assert_raises(ArgumentError) do
          RocketJob::Sliced::Writer::Output.collect(job, input_slice: slice, append: true) do |writer|
            writer << {"name" => "Jill", "age" => 22}
          end
        end
        assert_equal ["Jack,21"], job.output.first.to_a
      end

      it "raises at the first result of a retry of a slice whose results Rocket Job 7 wrote, also when each was nil" do
        job.output_category.nils = true
        job.upload_slice([{"name" => "Jack", "age" => 21}, {"name" => "Jill", "age" => 22}])
        job.save!
        slice = job.input.first
        # Rocket Job 7 kept the nil result of a category that keeps nils as it is.
        job.output.insert([nil], slice)

        error = assert_raises(ArgumentError) do
          RocketJob::Sliced::Writer::Output.collect(job, input_slice: slice, append: true) do |writer|
            writer << {"name" => "Jill", "age" => 22}
          end
        end
        assert_includes error.message, "cannot append rows in the :csv format to the lines that Rocket Job 7 wrote"
        assert_equal [nil], job.output.first.to_a
      end

      %i[bz2 encrypted_bz2].each do |serializer|
        it "appends the rows of a retry to the rows that an earlier attempt compressed with the #{serializer} serializer" do
          job.output_category.serializer = serializer
          job.upload_slice([{"name" => "Jack", "age" => 21}, {"name" => "Jill", "age" => 22}, {"name" => "Bo", "age" => 3}])
          job.save!
          failures = 0
          job.stub(:perform, lambda { |record|
            if record["name"] == "Jill" && failures.zero?
              failures += 1
              raise(ArgumentError, "Jill")
            end
            record
          }) do
            assert_raises(ArgumentError) { job.perform_now }
            assert_equal 2, job.input.failed.first.processing_at_record
            job.input.requeue_failed
            job.perform_now
          end

          assert_predicate job, :completed?
          text = IOStreams.temp_file("tabular_output_test", ".csv.bz2") do |path|
            job.download(path.to_s)
            IOStreams.path(path.to_s).read
          end

          assert_equal "name,age\nJack,21\nJill,22\nBo,3\n", text
        end
      end

      it "raises for a result of another kind than the first, naming it" do
        error = assert_raises(ArgumentError) { job.output_category.output_records([{"name" => "Jack"}, "Jill"]) }

        assert_includes error.message, "must return a Hash, as the first result is, for the :csv format, not a String"
      end

      it "raises for the rows of a retry under another header row than an earlier attempt wrote" do
        slice = RocketJob::Sliced::Slice.new(records: IOStreams.slice({"rows" => ["Jack,21"], "header" => %w[name age], "format" => "csv", "record_number" => 1}))

        assert_raises(ArgumentError) do
          slice.append_records(IOStreams.slice({"rows" => ["21,Jill"], "header" => %w[age name], "format" => "csv", "record_number" => 1}))
        end
      end

      it "appends the rows of a retry to the rows that an earlier attempt wrote" do
        job.upload_slice([{"name" => "Jack", "age" => 21}, {"name" => "Jill", "age" => 22}])
        job.save!
        slice = job.input.first
        RocketJob::Sliced::Writer::Output.collect(job, input_slice: slice) { |writer| writer << {"name" => "Jack", "age" => 21} }
        RocketJob::Sliced::Writer::Output.collect(job, input_slice: slice, append: true) do |writer|
          writer << {"name" => "Jill", "age" => 22}
        end

        assert_equal ["Jack,21", "Jill,22"], job.output.first.to_a
        assert_equal %w[name age], job.output.first.records.header
      end
    end
  end
end

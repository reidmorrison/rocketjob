require_relative "../test_helper"

module Jobs
  class UploadFileJobTest < Minitest::Test
    class TestJob < RocketJob::Job
      field :upload_file_name, type: String

      def upload(file_name)
        self.upload_file_name = file_name
      end

      def perform
      end
    end

    class BatchTestJob < RocketJob::Job
      include RocketJob::Batch

      # An input_category of :main is automatically created if none is specified

      # Collect output from this job
      output_category

      field :user_id, type: Integer

      def perform(row)
        row
      end
    end

    class BadJob < RocketJob::Job
      def perform
      end
    end

    # Responds to upload_file_name= but not #upload.
    class UploadNameJob < RocketJob::Job
      field :upload_file_name, type: String

      def perform
      end
    end

    # Responds to full_file_name= but not #upload or upload_file_name=.
    class FullNameJob < RocketJob::Job
      field :full_file_name, type: String

      def perform
      end
    end

    # Takes any keyword arguments with the file to upload.
    class KeywordsJob < RocketJob::Job
      field :upload_file_name, type: String
      field :original_file_name, type: String

      def upload(file_name, **options)
        self.upload_file_name   = file_name
        self.original_file_name = options[:file_name]
      end

      def perform
      end
    end

    # Raises once it is saved, such as from a callback of the application.
    class SavedThenFailsJob < BatchTestJob
      after_create { raise(ArgumentError, "Failed after the job was saved") }
    end

    describe RocketJob::Jobs::UploadFileJob do
      include SemanticLogger::Test::Minitest

      before do
        RocketJob::Job.delete_all
      end

      let :job do
        RocketJob::Jobs::UploadFileJob.new(
          job_class_name:   UploadFileJobTest::TestJob.name,
          upload_file_name: __FILE__
        )
      end

      let :batch_job do
        RocketJob::Jobs::UploadFileJob.new(
          job_class_name:   UploadFileJobTest::BatchTestJob.name,
          upload_file_name: IOStreams.path("test", "batch", "files", "test.csv"),
          properties:       {
            "user_id"           => 341,
            "input_categories"  => [
              {"format" => "csv"}
            ],
            "output_categories" => [
              {
                "format" => "csv",
                "schema" => {"fields" => [{"name" => "first_name"}, {"name" => "last_name"}]}
              }
            ]
          }
        )
      end

      describe "#display_attributes" do
        it "shows the properties as stored when the job class is not a Rocket Job" do
          %w[String RUBY_VERSION RocketJob::Category::Input].each do |name|
            job = RocketJob::Jobs::UploadFileJob.new(job_class_name: name, properties: {"file_name" => "sftp://u:p@h/a"})

            assert_equal({"file_name" => "sftp://u:p@h/a"}, job.display_attributes["properties"], name)
          end
        end

        it "shows the original file name without its credentials" do
          job.original_file_name = "sftp://user:secret@sftp.example.org/in/data.csv"

          assert_equal "sftp://sftp.example.org/in/data.csv", job.display_attributes["original_file_name"]
          assert_equal "sftp://user:secret@sftp.example.org/in/data.csv", job.original_file_name
        end

        it "shows the original file name that Dirmon records as it is" do
          ["/in/data#2026.csv.gz", "sftp://sftp.example.org/in/data%232026.csv.gz", "/tmp/dirmon_in/caf\\xE9.csv",
           "sftp://sftp.example.org/in/café.csv"].each do |name|
            job.original_file_name = name

            assert_equal name, job.display_attributes["original_file_name"]
          end
        end

        it "shows the paths in the properties without their credentials" do
          batch_job.properties["input_categories"].first["file_name"] = "sftp://user:secret@sftp.example.org/in.csv"
          attrs = batch_job.display_attributes

          assert_equal "sftp://sftp.example.org/in.csv", attrs["properties"]["input_categories"].first["file_name"]
          assert_equal "sftp://user:secret@sftp.example.org/in.csv", batch_job.properties["input_categories"].first["file_name"]
        end
      end

      describe ".job_class_errors" do
        it "is empty for a job class that it can start" do
          assert_empty RocketJob::Jobs::UploadFileJob.job_class_errors(UploadFileJobTest::TestJob.name)
          assert_empty RocketJob::Jobs::UploadFileJob.job_class_errors(UploadFileJobTest::FullNameJob.name)
        end

        it "names a job class without a method to upload the file with" do
          assert_equal ["Jobs::UploadFileJobTest::BadJob must implement any one of: :upload :upload_file_name= :full_file_name= instance methods"],
                       RocketJob::Jobs::UploadFileJob.job_class_errors(UploadFileJobTest::BadJob.name)
        end

        it "names a class that is not a job, or is not defined" do
          assert_equal ["Job Hash must be defined and inherit from RocketJob::Job"],
                       RocketJob::Jobs::UploadFileJob.job_class_errors("Hash")
          assert_equal ["Job No::Such::Constant must be defined and inherit from RocketJob::Job"],
                       RocketJob::Jobs::UploadFileJob.job_class_errors("No::Such::Constant")
          assert_equal ["Job RocketJob::VERSION must be defined and inherit from RocketJob::Job"],
                       RocketJob::Jobs::UploadFileJob.job_class_errors("RocketJob::VERSION")
        end
      end

      describe ".job_errors" do
        it "is empty when the job class can be built from the properties" do
          assert_empty RocketJob::Jobs::UploadFileJob.job_errors(UploadFileJobTest::BatchTestJob.name, batch_job.properties)
        end

        it "names a job class that it cannot start, without asking it about the properties" do
          assert_equal ["Job Hash must be defined and inherit from RocketJob::Job"],
                       RocketJob::Jobs::UploadFileJob.job_errors("Hash", {"does_not_exist" => 1})
        end

        it "is empty for a job class that this process does not load, which an UploadFileJob accepts" do
          assert_empty RocketJob::Jobs::UploadFileJob.job_errors("Not::Loaded::Here", {"does_not_exist" => 1})
        end

        it "names the properties that the job class cannot be built from" do
          messages = RocketJob::Jobs::UploadFileJob.job_errors(
            UploadFileJobTest::BatchTestJob.name, {"output_categories" => [{"name" => "other"}]}
          )

          assert_equal 1, messages.size
          assert_includes messages.first, "other"
        end
      end

      describe "#valid?" do
        it "with valid job and upload_file_name" do
          assert_predicate job, :valid?
        end

        it "validates upload_file_name" do
          job.upload_file_name = ""

          refute_predicate job, :valid?
          assert_includes job.errors.messages[:upload_file_name], "Upload file name can't be blank."
        end

        it "validates file does not exist" do
          job.upload_file_name = "/tmp/blah"

          refute_predicate job, :valid?
          assert_includes job.errors.messages[:upload_file_name], "Upload file: /tmp/blah does not exist."
        end

        it "does not check that the file of a saved job still exists, since it is moved once it is uploaded" do
          file_name = File.join(Dir.tmpdir, "upload_file_job_#{SecureRandom.hex}.csv")
          File.write(file_name, "a,b\n")
          job.upload_file_name = file_name
          job.save!
          File.delete(file_name)
          saved = RocketJob::Jobs::UploadFileJob.find(job.id)

          assert_predicate saved, :valid?, -> { saved.errors.full_messages.inspect }
          saved.abort!

          assert_predicate RocketJob::Jobs::UploadFileJob.find(job.id), :aborted?
        end

        it "checks that the file exists when the file name of a saved job is changed" do
          job.save!
          saved = RocketJob::Jobs::UploadFileJob.find(job.id)
          saved.upload_file_name = "/tmp/blah"

          refute_predicate saved, :valid?
          assert_includes saved.errors.messages[:upload_file_name], "Upload file: /tmp/blah does not exist."
        end

        describe "a file that is not local" do
          let(:sftp_path) { IOStreams.path("sftp://jack:secret@sftp.example.org/in/data.csv") }

          def valid_with(path)
            job.stub(:upload_file_name, path) { job.valid? }
          end

          it "checks that the file exists on its storage" do
            sftp_path.define_singleton_method(:exist?) { false }

            refute valid_with(sftp_path)
            assert_includes job.errors.messages[:upload_file_name],
                            "Upload file: sftp://sftp.example.org/in/data.csv does not exist."
          end

          it "accepts a file that exists on its storage" do
            sftp_path.define_singleton_method(:exist?) { true }

            assert valid_with(sftp_path), -> { job.errors.messages.inspect }
          end

          it "raises what does not say whether the storage can be asked, such as a path that is not allowed" do
            sftp_path.define_singleton_method(:exist?) { raise IOStreams::Errors::AccessDenied, "not allowed" }

            assert_raises(IOStreams::Errors::AccessDenied) { valid_with(sftp_path) }
          end

          {
            "cannot be reached"          => -> { raise IOStreams::Errors::Unavailable.tag(Errno::ECONNREFUSED.new, "sftp") },
            "may not be read"            => -> { raise IOStreams::Errors::PermissionDenied.tag(Errno::EACCES.new, "sftp") },
            "has a host that is unknown" => -> { raise SocketError, "getaddrinfo: nodename nor servname provided" },
            "needs a gem not installed"  => -> { raise LoadError, "Please install the gem 'net-sftp'" },
            "raises an untagged error"   => -> { raise ArgumentError, "missing region; use :region option" },
            "cannot answer"              => -> { raise NotImplementedError }
          }.each_pair do |reason, exist|
            it "saves the job when the storage #{reason}, since it is checked when the job runs" do
              sftp_path.define_singleton_method(:exist?, &exist)

              assert valid_with(sftp_path), -> { job.errors.messages.inspect }
            end
          end
        end

        it "validates a url whose scheme IOStreams does not know" do
          job.upload_file_name = "s4://bucket/blah.csv"

          refute_predicate job, :valid?
          assert_includes job.errors.messages[:upload_file_name],
                          "Upload file name is not a path or url that IOStreams can read."
        end

        it "does not validate the scheme of a saved url, which the servers that run the job can register" do
          job.upload_file_name = "myco://bucket/blah.csv"
          job.save!(validate: false)
          saved = RocketJob::Jobs::UploadFileJob.find(job.id)

          assert_predicate saved, :valid?, -> { saved.errors.full_messages.inspect }
          saved.abort!

          assert_predicate RocketJob::Jobs::UploadFileJob.find(job.id), :aborted?
        end

        it "validates the scheme of a saved url that is changed" do
          job.upload_file_name = "myco://bucket/blah.csv"
          job.save!(validate: false)
          saved = RocketJob::Jobs::UploadFileJob.find(job.id)
          saved.upload_file_name = "s4://bucket/blah.csv"

          refute_predicate saved, :valid?
        end

        it "checks the filesystem if the url scheme is file for upload_file_name" do
          job.upload_file_name = "file:/foo/blah"

          refute_predicate job, :valid?
        end

        it "validates job_class_name" do
          job.job_class_name = UploadFileJobTest::BadJob.name

          refute_predicate job, :valid?
          message = "Jobs::UploadFileJobTest::BadJob must implement any one of: :upload :upload_file_name= :full_file_name= instance methods"

          assert_includes job.errors.messages[:job_class_name], message
        end

        it "validates the job class inherits from RocketJob::Job" do
          job.job_class_name = "Hash"

          refute_predicate job, :valid?
          assert_includes job.errors.messages[:job_class_name],
                          "Job Hash must be defined and inherit from RocketJob::Job"
        end

        it "validates the properties for the job class that the job class name is changed to" do
          job.job_class_name = UploadFileJobTest::BatchTestJob.name
          job.properties     = {"input_categories" => [{"name" => "main", "format" => "csv"}]}

          assert_predicate job, :valid?, -> { job.errors.full_messages.inspect }
          job.job_class_name = UploadFileJobTest::TestJob.name

          refute_predicate job, :valid?
          assert(job.errors.messages[:properties].any? { |m| m.include?("input_categories") })
        end

        it "is valid when the job class name cannot be resolved" do
          # job_class rescues NameError and returns nil, so the class based
          # validations are skipped.
          job.job_class_name = "No::Such::Constant"

          assert_predicate job, :valid?, job.errors.messages
        end

        it "rejects unknown top level properties" do
          job.properties = {"does_not_exist" => 1}

          refute_predicate job, :valid?
          assert(job.errors.messages[:properties].any? { |m| m.include?("does_not_exist") })
        end

        describe "of a batch job" do
          before do
            job.job_class_name = UploadFileJobTest::BatchTestJob.name
          end

          it "allows valid category properties" do
            job.properties = {"input_categories" => [{"name" => "main", "encoding" => "Windows-1252"}]}

            assert_predicate job, :valid?, job.errors.messages
          end

          it "rejects unknown category properties" do
            job.properties = {"input_categories" => [{"name" => "main", "not_a_category_field" => 1}]}

            refute_predicate job, :valid?
            assert_equal ["Input category main: Unknown property: not_a_category_field"], job.errors.messages[:properties]
          end

          describe "saved with properties that the job class no longer accepts" do
            # Returns [RocketJob::Jobs::UploadFileJob] the job read from the database, saved with an output category
            # that its job class does not define, such as before the class changed.
            let :saved do
              job.save!
              RocketJob::Jobs::UploadFileJob.collection.update_one(
                {_id: job.id}, {"$set" => {"properties" => {"output_categories" => [{"name" => "other"}]}}}
              )
              RocketJob::Jobs::UploadFileJob.find(job.id)
            end

            it "can still be aborted" do
              assert_predicate saved, :valid?, -> { saved.errors.full_messages.inspect }
              saved.abort!

              assert_predicate RocketJob::Jobs::UploadFileJob.find(job.id), :aborted?
            end

            it "fails when it runs and builds the job" do
              error = assert_raises(ArgumentError) { saved.perform_now }

              assert_includes error.message, "Unknown Output Category: :other"
            end

            it "can still be aborted when Rocket Job 7 saved them with a mode, which is converted when it is read" do
              job.save!
              RocketJob::Jobs::UploadFileJob.collection.update_one(
                {_id: job.id},
                {
                  "$set" => {
                    "properties" => {
                      "input_categories"  => [{"format" => "csv", "mode" => "hash"}],
                      "output_categories" => [{"name" => "other"}]
                    }
                  }
                }
              )
              v7 = RocketJob::Jobs::UploadFileJob.find(job.id)

              assert_predicate v7, :changed?
              v7.abort!
              stored = RocketJob::Jobs::UploadFileJob.collection.find(_id: job.id).first

              assert_equal "aborted", stored["state"]
              assert_equal [{"format" => "csv", "validate_rows" => true}], stored["properties"]["input_categories"]
            end

            it "checks converted properties that are then changed" do
              job.save!
              RocketJob::Jobs::UploadFileJob.collection.update_one(
                {_id: job.id}, {"$set" => {"properties" => {"input_categories" => [{"format" => "csv", "mode" => "hash"}]}}}
              )
              v7 = RocketJob::Jobs::UploadFileJob.find(job.id)
              v7.properties = v7.properties.merge("output_categories" => [{"name" => "other"}])

              refute_predicate v7, :valid?
            end

            it "checks the properties when they are changed" do
              saved.properties = {"output_categories" => [{"name" => "another"}]}

              refute_predicate saved, :valid?
              assert(saved.errors.messages[:properties].any? { |m| m.include?("another") })
            end

            it "checks the properties when the job class name is changed" do
              saved.job_class_name = UploadFileJobTest::TestJob.name

              refute_predicate saved, :valid?
              assert(saved.errors.messages[:properties].any? { |m| m.include?("output_categories") })
            end
          end

          it "rejects a category value that is not valid" do
            job.properties = {"output_categories" => [{"name" => "main", "encoding" => "UTF-16"}]}

            refute_predicate job, :valid?
            assert_equal ["Output category main: Encoding \"UTF-16\" writes a byte order mark in front of each " \
                          "piece of text, so name its byte order, such as UTF-16LE"],
                         job.errors.messages[:properties]
          end
        end
      end

      describe "#perform" do
        it "creates the job" do
          job.perform_now

          assert_equal 1, UploadFileJobTest::TestJob.count
          assert UploadFileJobTest::TestJob.first
        end

        it "calls upload" do
          job.perform_now

          assert job = UploadFileJobTest::TestJob.first
          assert_equal __FILE__, job.upload_file_name
        end

        it "calls upload without the original_file_name when its upload does not take it, as Dirmon always sets it" do
          job.original_file_name = "file.rb"
          job.perform_now

          assert created_job = UploadFileJobTest::TestJob.first
          assert_equal __FILE__, created_job.upload_file_name
        end

        it "calls upload with the original_file_name when its upload takes any keyword argument" do
          job.job_class_name     = UploadFileJobTest::KeywordsJob.name
          job.original_file_name = "file.rb"
          job.perform_now

          assert created_job = UploadFileJobTest::KeywordsJob.first
          assert_equal __FILE__, created_job.upload_file_name
          assert_equal "file.rb", created_job.original_file_name
        end

        it "names the job class when this process does not define it" do
          job.job_class_name = "Not::Loaded::Here"
          error = assert_raises(ArgumentError) { job.perform_now }

          assert_equal "Job Not::Loaded::Here must be defined and inherit from RocketJob::Job", error.message
        end

        it "calls upload with original_file_name" do
          batch_job.perform_now

          assert created_job = UploadFileJobTest::BatchTestJob.first
          assert_equal "test/batch/files/test.csv", created_job.input_category.file_name.to_s
        end

        it "retains the original_file_name when present" do
          batch_job.original_file_name = "file.rb"
          batch_job.perform_now

          assert created_job = UploadFileJobTest::BatchTestJob.first
          assert_equal "file.rb", created_job.input_category.file_name.to_s
        end

        it "retains input and output categories" do
          batch_job.perform_now

          assert created_job = UploadFileJobTest::BatchTestJob.first
          assert_equal :csv, created_job.input_category.format
          assert_equal :csv, created_job.output_category.format
          assert_equal({"fields" => [{"name" => "first_name"}, {"name" => "last_name"}]},
                       created_job.output_category.schema)
        end

        it "uploads the file in the encoding that its properties set on the input category, as a Dirmon entry can" do
          IOStreams.temp_file("upload_file_job_test", ".csv") do |path|
            ::File.binwrite(path.to_s, "name,city\nJos\xE9,Z\xFCrich\n".b)
            upload_job = RocketJob::Jobs::UploadFileJob.new(
              job_class_name:   UploadFileJobTest::BatchTestJob.name,
              upload_file_name: path.to_s,
              properties:       {"input_categories" => [{"format" => "csv", "encoding" => "Windows-1252"}]}
            )

            assert_predicate upload_job, :valid?, -> { upload_job.errors.full_messages }
            upload_job.perform_now
          end

          assert created_job = UploadFileJobTest::BatchTestJob.first
          assert_equal "Windows-1252", created_job.input_category.encoding
          assert_equal ["José,Zürich"], created_job.input.collect(&:to_a).flatten
        ensure
          created_job&.cleanup!
        end

        it "starts the job of an UploadFileJob that Rocket Job 7 saved with the :hash mode, with validate_rows" do
          batch_job.save!
          RocketJob::Jobs::UploadFileJob.collection.update_one(
            {_id: batch_job.id}, {"$set" => {"properties.input_categories" => [{"format" => "csv", "mode" => "hash"}]}}
          )
          saved = RocketJob::Jobs::UploadFileJob.find(batch_job.id)

          assert_equal [{"format" => "csv", "validate_rows" => true}], saved.properties["input_categories"]
          assert_predicate saved, :valid?, -> { saved.errors.full_messages }

          saved.save!
          stored = RocketJob::Jobs::UploadFileJob.collection.find(_id: saved.id).first

          assert_equal [{"format" => "csv", "validate_rows" => true}], stored["properties"]["input_categories"]

          saved.perform_now

          assert created_job = UploadFileJobTest::BatchTestJob.first
          assert created_job.input_category.validate_rows
        ensure
          created_job&.cleanup!
        end

        it "assigns the supplied job_id to the downstream job" do
          id         = BSON::ObjectId.new
          job.job_id = id
          job.perform_now

          assert created_job = UploadFileJobTest::TestJob.first
          assert_equal id, created_job.id
        end

        describe "run again for the same job_id, as Dirmon sets it" do
          let(:job_id) { BSON::ObjectId.new }

          before do
            batch_job.job_id = job_id
          end

          after do
            UploadFileJobTest::BatchTestJob.new(id: job_id).cleanup!
          end

          # Returns [Array<String>] the records in the input of the job with the job_id.
          def uploaded_records
            UploadFileJobTest::BatchTestJob.new(id: job_id).input.collect(&:to_a).flatten
          end

          # Returns [RocketJob::Jobs::UploadFileJob] another UploadFileJob with the same settings, as when a run is retried.
          def run_again
            RocketJob::Jobs::UploadFileJob.new(
              batch_job.attributes.slice("job_class_name", "upload_file_name", "properties", "job_id")
            )
          end

          it "removes what an earlier run uploaded before it stopped, such as when its server was killed" do
            # The earlier run did not save the job.
            UploadFileJobTest::BatchTestJob.new(id: job_id).upload_slice(["Joe Black,23 Where Rd,FL,12452"] * 2)
            batch_job.perform_now

            assert_equal 3, uploaded_records.size, -> { uploaded_records.inspect }
            assert_equal 3, UploadFileJobTest::BatchTestJob.find(job_id).record_count
          end

          it "completes without uploading the file again into the job that an earlier run saved" do
            batch_job.perform_now
            again  = run_again
            events = semantic_logger_events { again.perform_now }

            assert_predicate again, :completed?
            assert_equal 1, UploadFileJobTest::BatchTestJob.count
            assert_equal 3, uploaded_records.size, -> { uploaded_records.inspect }
            assert(events.any? { |event| event.message.include?(job_id.to_s) }, -> { events.map(&:message).inspect })
          end

          it "keeps what it uploaded into a job that it saved, when saving it raises" do
            batch_job.job_class_name = UploadFileJobTest::SavedThenFailsJob.name
            error = assert_raises(ArgumentError) { batch_job.perform_now }

            assert_equal "Failed after the job was saved", error.message
            assert UploadFileJobTest::SavedThenFailsJob.find(job_id)
            assert_equal 3, uploaded_records.size, -> { uploaded_records.inspect }
          end
        end

        it "assigns upload_file_name when the job has no #upload method" do
          job.job_class_name = UploadFileJobTest::UploadNameJob.name
          job.perform_now

          assert created_job = UploadFileJobTest::UploadNameJob.first
          assert_equal __FILE__, created_job.upload_file_name
        end

        it "assigns full_file_name when that is the only writer available" do
          job.job_class_name = UploadFileJobTest::FullNameJob.name
          job.perform_now

          assert created_job = UploadFileJobTest::FullNameJob.first
          assert_equal __FILE__, created_job.full_file_name
        end
      end
    end
  end
end

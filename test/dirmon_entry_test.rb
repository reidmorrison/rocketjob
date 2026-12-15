require_relative "test_helper"

class DirmonEntryTest < Minitest::Test
  class TestJob < RocketJob::Job
    # Dirmon will store the filename in this property when starting the job
    field :upload_file_name, type: IOStreams::Path

    field :user_id, type: Integer

    def perform
      # Do something with the file name stored in :upload_file_name
    end
  end

  # Has none of the methods that an UploadFileJob uploads a file with.
  class NoUploadJob < RocketJob::Job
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

  describe RocketJob::DirmonEntry do
    include SemanticLogger::Test::Minitest

    let :archive_directory do
      "/tmp/archive_directory"
    end

    let :archive_path do
      IOStreams.path(archive_directory)
    end

    let :dirmon_entry do
      dirmon_entry = RocketJob::DirmonEntry.new(
        name:              "Test",
        job_class_name:    "DirmonEntryTest::TestJob",
        pattern:           "test/files/**",
        properties:        {user_id: 341},
        archive_directory: archive_directory
      )
      dirmon_entry.enable!

      assert_predicate dirmon_entry, :valid?, dirmon_entry.errors.messages.ai
      dirmon_entry
    end

    let :batch_dirmon_entry do
      dirmon_entry = RocketJob::DirmonEntry.new(
        name:              "Batch Test",
        job_class_name:    "DirmonEntryTest::BatchTestJob",
        pattern:           "test/files/**",
        properties:        {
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
        },
        archive_directory: archive_directory
      )
      dirmon_entry.enable!

      assert_predicate dirmon_entry, :valid?, dirmon_entry.errors.messages.ai
      dirmon_entry
    end

    before do
      RocketJob::Jobs::DirmonJob.delete_all
      RocketJob::Jobs::UploadFileJob.delete_all
      RocketJob::DirmonEntry.delete_all
    end

    describe ".config" do
      it "support multiple databases" do
        assert_equal TEST_DATABASE, RocketJob::DirmonEntry.collection.database.name
      end
    end

    describe "#job_class" do
      describe "with a nil job_class_name" do
        it "return nil" do
          entry = RocketJob::DirmonEntry.new

          assert_nil entry.job_class
        end
      end

      describe "with an unknown job_class_name" do
        it "return nil" do
          entry = RocketJob::DirmonEntry.new(job_class_name: "FakeJobThatDoesNotExistAnyWhereIPromise")

          assert_nil entry.job_class
        end
      end

      describe "with a valid job_class_name" do
        it "return job class" do
          entry = RocketJob::DirmonEntry.new(job_class_name: "RocketJob::Job")

          assert_equal RocketJob::Job, entry.job_class
          assert_equal 0, entry.properties.size
        end
      end
    end

    describe ".whitelist_paths" do
      it "default to []" do
        assert_equal [], RocketJob::DirmonEntry.whitelist_paths
      end
    end

    describe ".get_whitelist_paths" do
      after do
        RocketJob::DirmonEntry.whitelist_paths.each { |path| RocketJob::DirmonEntry.delete_whitelist_path(path) }
      end

      it "returns a copy that does not mutate the original" do
        path = RocketJob::DirmonEntry.add_whitelist_path("test/files")
        copy = RocketJob::DirmonEntry.get_whitelist_paths

        assert_equal [path], copy

        copy << "should-not-leak"

        refute_includes RocketJob::DirmonEntry.whitelist_paths, "should-not-leak"
      end
    end

    describe ".counts_by_state" do
      it "returns the number of entries in each state" do
        dirmon_entry # enabled and persisted

        failing = RocketJob::DirmonEntry.new(
          name:              "Failing",
          job_class_name:    "DirmonEntryTest::TestJob",
          pattern:           "test/other/**",
          properties:        {user_id: 341},
          archive_directory: archive_directory
        )
        failing.enable!
        failing.fail!("worker:1", "boom")

        counts = RocketJob::DirmonEntry.counts_by_state

        assert_equal 1, counts[:enabled]
        assert_equal 1, counts[:failed]
      end
    end

    describe ".add_whitelist_path" do
      after do
        RocketJob::DirmonEntry.whitelist_paths.each { |path| RocketJob::DirmonEntry.delete_whitelist_path(path) }
      end

      it "convert relative path to an absolute one" do
        path = IOStreams.path("test/files").realpath.to_s

        assert_equal path, RocketJob::DirmonEntry.add_whitelist_path("test/files")
        assert_equal [path], RocketJob::DirmonEntry.whitelist_paths
      end

      it "prevent duplicates" do
        path = IOStreams.path("test/files").realpath.to_s

        assert_equal path, RocketJob::DirmonEntry.add_whitelist_path("test/files")
        assert_equal path, RocketJob::DirmonEntry.add_whitelist_path("test/files")
        assert_equal path, RocketJob::DirmonEntry.add_whitelist_path(path)
        assert_equal [path], RocketJob::DirmonEntry.whitelist_paths
      end

      it "raises NotFound for a path that does not exist" do
        assert_raises(IOStreams::Errors::NotFound) { RocketJob::DirmonEntry.add_whitelist_path("test/does_not_exist") }
        assert_empty RocketJob::DirmonEntry.whitelist_paths
      end
    end

    describe "#storage_unavailable!" do
      let :unavailable do
        IOStreams::Errors::Unavailable.tag(Errno::ECONNREFUSED.new("sftp.example.org"), "sftp://sftp.example.org/files")
      end

      it "keeps the entry enabled until max_unavailable_seconds" do
        dirmon_entry.storage_unavailable!("worker", unavailable)
        dirmon_entry.reload

        assert_predicate dirmon_entry, :enabled?
        assert dirmon_entry.unavailable_at
        assert_nil dirmon_entry.exception
      end

      it "keeps the time that the storage was first unavailable" do
        first_unavailable_at        = Time.at(Time.now.to_i - 60)
        dirmon_entry.unavailable_at = first_unavailable_at
        dirmon_entry.storage_unavailable!("worker", unavailable)

        assert_equal first_unavailable_at, dirmon_entry.reload.unavailable_at
      end

      it "fails the entry once the storage has been unavailable for longer than max_unavailable_seconds" do
        dirmon_entry.unavailable_at = Time.now - RocketJob::DirmonEntry.max_unavailable_seconds - 1
        dirmon_entry.storage_unavailable!("worker", unavailable)
        dirmon_entry.reload

        assert_predicate dirmon_entry, :failed?
        assert_equal "Errno::ECONNREFUSED", dirmon_entry.exception.class_name
        assert_equal "worker", dirmon_entry.exception.worker_name
      end

      it "fails the entry the first time when max_unavailable_seconds is 0" do
        dirmon_entry.stub(:max_unavailable_seconds, 0) do
          dirmon_entry.storage_unavailable!("worker", unavailable)
        end

        assert_predicate dirmon_entry.reload, :failed?
      end
    end

    describe "#storage_available!" do
      it "ends the outage" do
        dirmon_entry.unavailable_at = Time.now
        dirmon_entry.save!
        dirmon_entry.storage_available!

        assert_nil dirmon_entry.reload.unavailable_at
      end
    end

    describe "#enable!" do
      it "starts a new period in which the storage can be unavailable" do
        dirmon_entry.unavailable_at = Time.now - RocketJob::DirmonEntry.max_unavailable_seconds - 1
        dirmon_entry.fail!("worker", "Storage unavailable")
        dirmon_entry.enable!

        assert_nil dirmon_entry.reload.unavailable_at
      end
    end

    describe "#pattern_display_name" do
      it "returns a local pattern as is" do
        assert_equal "test/files/**", dirmon_entry.pattern_display_name
      end

      it "leaves out the credentials of a url" do
        dirmon_entry.pattern = "sftp://user:secret@sftp.example.org/in/*.csv"

        assert_equal "sftp://sftp.example.org/in/*.csv", dirmon_entry.pattern_display_name
      end

      it "does not show a url pattern with a query, which could hold a secret" do
        dirmon_entry.pattern = "sftp://user:secret@sftp.example.org/in/*.csv?password=other"

        assert_equal "(not a valid path)", dirmon_entry.pattern_display_name
      end

      it "does not show a pattern with a query after pattern characters that a url cannot hold" do
        dirmon_entry.pattern = "sftp://user:secret@sftp.example.org/in/*.{csv,txt}?password=other"

        assert_equal "(not a valid path)", dirmon_entry.pattern_display_name
      end

      it "leaves out a pattern that is not a valid path, since its credentials cannot be found" do
        dirmon_entry.pattern = "sftp://user:secret@sftp.example.org:port/in/*.csv"

        assert_equal "(not a valid path)", dirmon_entry.pattern_display_name
      end

      it "returns nil without a pattern" do
        assert_nil RocketJob::DirmonEntry.new.pattern_display_name
      end

      it "leaves out the credentials of a url with pattern characters that a url cannot hold" do
        dirmon_entry.pattern = "sftp://user:secret@sftp.example.org/in/*.{csv,txt}"

        assert_equal "sftp://sftp.example.org/in/*.{csv,txt}", dirmon_entry.pattern_display_name
      end

      it "shows a url with a character class" do
        dirmon_entry.pattern = "sftp://sftp.example.org/in/[ab]*.csv"

        assert_equal "sftp://sftp.example.org/in/[ab]*.csv", dirmon_entry.pattern_display_name
      end

      it "shows a url whose pattern starts at the directory after its host" do
        dirmon_entry.pattern = "sftp://user:secret@sftp.example.org/{in,out}/*.csv"

        assert_equal "sftp://sftp.example.org/{in,out}/*.csv", dirmon_entry.pattern_display_name
      end

      {
        "sftp://user:se{cret@sftp.example.org/in/*.csv"       => "sftp://sftp.example.org/in/*.csv",
        "sftp://user:se[cret@sftp.example.org/in/data.csv"    => "sftp://sftp.example.org/in/data.csv",
        "sftp://user:se{cret@sftp.example.org/in/*.{csv,txt}" => "sftp://sftp.example.org/in/*.{csv,txt}",
        "sftp://us{er:secret@sftp.example.org/in/*.csv"       => "sftp://sftp.example.org/in/*.csv",
        "sftp://us[er:secret@sftp.example.org/in/data.csv"    => "sftp://sftp.example.org/in/data.csv",
        "sftp://user:se{cret@[::1]:2222/{in,out}/*.csv"       => "sftp://[::1]:2222/{in,out}/*.csv"
      }.each_pair do |pattern, display_name|
        it "leaves out a user name or password that holds a pattern character: #{pattern}" do
          dirmon_entry.pattern = pattern

          assert_equal display_name, dirmon_entry.pattern_display_name
        end
      end

      # IOStreams cannot read these urls, and the first element with pattern characters is in their user name,
      # password, host or port, so that the pattern within the directory would show them.
      [
        "sftp://user:secret@sftp.ex{ample.org/in/*.csv",
        "sftp://user:secret@sftp.ex[ample.org/in/data.csv",
        "sftp://user:secret@sftp.ex\\ample.org/in/data.csv",
        "sftp://user:se{cret@sftp.ex{ample.org/in/*.csv",
        "sftp://user:secret@sftp.example.org:22{22/in/*.csv",
        "sftp://user:secret@[fe80::1%25en0]/in/*.csv",
        "sftp://user:secret@[::1/in/data.csv",
        "s3://key:se{cret@bucket/in/*.csv",
        "s3://key:se[cret@bucket/in/data.csv"
      ].each do |pattern|
        it "does not show a url whose pattern would start within its user name, password or host: #{pattern}" do
          dirmon_entry.pattern = pattern

          assert_equal "(not a valid path)", dirmon_entry.pattern_display_name
        end
      end
    end

    describe "#display_properties" do
      it "shows the paths in the properties without their credentials" do
        dirmon_entry.properties = {"user_id" => 341, "upload_file_name" => "sftp://user:secret@sftp.example.org/in.csv"}

        assert_equal({"user_id" => 341, "upload_file_name" => "sftp://sftp.example.org/in.csv"}, dirmon_entry.display_properties)
      end

      it "shows the paths in the categories of a batch job without their credentials" do
        batch_dirmon_entry.properties = {"input_categories" => [{"file_name" => "sftp://user:secret@sftp.example.org/in.csv"}]}

        assert_equal(
          {"input_categories" => [{"file_name" => "sftp://sftp.example.org/in.csv"}]},
          batch_dirmon_entry.display_properties
        )
      end

      it "shows the properties as stored when the job class is not defined" do
        dirmon_entry.job_class_name = "NoSuchJob"

        assert_equal dirmon_entry.properties, dirmon_entry.display_properties
      end

      it "shows the properties as stored when the job class is not a Rocket Job" do
        %w[String Comparable RUBY_VERSION RocketJob::Category::Input].each do |name|
          dirmon_entry.job_class_name = name

          assert_equal dirmon_entry.properties, dirmon_entry.display_properties, name
        end
      end
    end

    describe "#archive_directory_display_name" do
      it "returns a local directory as is" do
        assert_equal archive_directory, dirmon_entry.archive_directory_display_name
      end

      it "leaves out the credentials of a url" do
        dirmon_entry.archive_directory = "sftp://user:secret@sftp.example.org/archive"

        assert_equal "sftp://sftp.example.org/archive", dirmon_entry.archive_directory_display_name
      end
    end

    describe "#replicate" do
      it "copies the settings, overridden by the supplied attributes" do
        entry = dirmon_entry.replicate(name: "Copy", pattern: "test/other/**")

        assert_predicate entry, :new_record?
        refute_equal dirmon_entry.id, entry.id
        assert_equal "Copy", entry.name
        assert_equal "test/other/**", entry.pattern
        assert_equal dirmon_entry.job_class_name, entry.job_class_name
        assert_equal dirmon_entry.archive_directory, entry.archive_directory
        assert_equal dirmon_entry.properties, entry.properties
        assert entry.save, entry.errors.messages.ai
      end

      it "does not copy what happened to the entry" do
        dirmon_entry.unavailable_at = Time.now - RocketJob::DirmonEntry.max_unavailable_seconds - 1
        dirmon_entry.fail!("worker", "Storage unavailable")
        entry = dirmon_entry.replicate(name: "Copy", pattern: "test/other/**")

        assert_predicate entry, :pending?
        assert_nil entry.exception
        assert_nil entry.unavailable_at
      end

      it "is not valid until its name and pattern are changed, since each must be unique" do
        dirmon_entry.save!
        entry = dirmon_entry.replicate

        refute entry.save
        assert_includes entry.errors[:name], "has already been taken"
        assert_includes entry.errors[:pattern], "has already been taken"
      end

      it "copies only the settings of the entry" do
        dirmon_entry.unavailable_at = Time.now
        entry = dirmon_entry.replicate

        assert_equal %w[_id archive_directory job_class_name name pattern properties state],
                     entry.attributes.compact.keys.sort
      end

      it "does not share its properties with the entry" do
        entry = dirmon_entry.replicate
        entry.properties[:user_id] = 42

        assert_equal 341, dirmon_entry.properties[:user_id]
      end
    end

    describe "#fail!" do
      it "fail with message" do
        dirmon_entry.fail!("myworker:2323", "oh no")

        assert_predicate dirmon_entry, :failed?
        assert_equal "RocketJob::DirmonEntryException", dirmon_entry.exception.class_name
        assert_equal "oh no", dirmon_entry.exception.message
      end

      it "fail with exception" do
        exception = nil
        begin
          RocketJob.blah
        rescue Exception => e
          exception = e
        end
        dirmon_entry.fail!("myworker:2323", exception)

        assert_predicate dirmon_entry, :failed?
        assert_equal exception.class.name.to_s, dirmon_entry.exception.class_name
        assert_includes dirmon_entry.exception.message, "undefined method", dirmon_entry.attributes.inspect
      end
    end

    describe "#validate" do
      it "strip_whitespace" do
        dirmon_entry.pattern           = " test/files/*"
        dirmon_entry.archive_directory = " test/archive/ "

        assert_predicate dirmon_entry, :valid?
        assert_equal "test/files/*", dirmon_entry.pattern
        assert_equal "test/archive/", dirmon_entry.archive_directory
      end

      describe "pattern" do
        it "present" do
          dirmon_entry.pattern = nil

          refute_predicate dirmon_entry, :valid?
          assert_equal ["can't be blank"], dirmon_entry.errors[:pattern], dirmon_entry.errors.messages.ai
        end

        [
          "sftp://sftp.example.org/allowed/../secret/*.csv",
          "sftp://user:secret@sftp.example.org/allowed/%2e%2E/secret/*.csv",
          "sftp://sftp.example.org/allowed/./in/*.csv",
          "sftp://sftp.example.org/allowed/*/../../secret/*.csv",
          "s3://bucket/allowed/../secret/*.csv",
          # IOStreams decodes an encoded `/` into a separator, so that these list `/allowed/../secret`.
          "sftp://sftp.example.org/allowed/..%2Fsecret/*.csv",
          "sftp://sftp.example.org/allowed/%2E%2E%2Fsecret/*.csv",
          # A name that decodes to a byte that is not valid UTF-8, such as the Latin-1 `é` of `caf%E9`.
          "sftp://sftp.example.org/allowed/caf%E9/../../secret/*.csv"
        ].each do |pattern|
          it "rejects a url with a `.` or `..` directory, which its store does not resolve to a real path: #{pattern}" do
            dirmon_entry.pattern = pattern

            refute_predicate dirmon_entry, :valid?
            assert_equal ["cannot have a `.` or `..` directory in a url"], dirmon_entry.errors[:pattern]
          end
        end

        it "accepts a url with names that start with a dot" do
          dirmon_entry.pattern = "sftp://sftp.example.org/in/.hidden/..data/*.csv"

          assert_predicate dirmon_entry, :valid?, -> { dirmon_entry.errors.messages.ai }
        end

        it "accepts a local pattern with a `..` directory, whose files are checked by their real paths" do
          dirmon_entry.pattern = "test/../test/files/*"

          assert_predicate dirmon_entry, :valid?, -> { dirmon_entry.errors.messages.ai }
        end
      end

      describe "name" do
        # Returns [RocketJob::DirmonEntry] a new entry with the supplied name and pattern.
        def entry_named(name, pattern)
          RocketJob::DirmonEntry.new(name: name, job_class_name: "DirmonEntryTest::TestJob", pattern: pattern)
        end

        it "can be left out of any number of entries, since it is optional" do
          entry_named(nil, "test/files/a/*").save!
          entry = entry_named(nil, "test/files/b/*")

          assert_predicate entry, :valid?, -> { entry.errors.messages.ai }
        end

        it "can be left blank in any number of entries, as a web form submits a name that is left out" do
          entry_named("", "test/files/a/*").save!
          entry = entry_named("", "test/files/b/*")

          assert_predicate entry, :valid?, -> { entry.errors.messages.ai }
        end

        it "is unique" do
          entry_named("Orders", "test/files/a/*").save!
          entry = entry_named("Orders", "test/files/b/*")

          refute_predicate entry, :valid?
          assert_equal ["has already been taken"], entry.errors[:name]
        end
      end

      describe "job_class_name" do
        it "ensure presence" do
          dirmon_entry.job_class_name = nil

          refute_predicate dirmon_entry, :valid?
          assert_equal ["can't be blank"], dirmon_entry.errors[:job_class_name], dirmon_entry.errors.messages.ai
        end

        it "is a RocketJob::Job" do
          dirmon_entry.job_class_name = "String"

          refute_predicate dirmon_entry, :valid?
          assert_equal ["Job String must be defined and inherit from RocketJob::Job"], dirmon_entry.errors[:job_class_name], dirmon_entry.errors.messages.ai
        end

        it "is invalid" do
          dirmon_entry.job_class_name = "Blah"

          refute_predicate dirmon_entry, :valid?
          assert_equal ["Job Blah must be defined and inherit from RocketJob::Job"], dirmon_entry.errors[:job_class_name], dirmon_entry.errors.messages.ai
        end

        it "can be started by an UploadFileJob, which uploads the file with one of its methods" do
          dirmon_entry.job_class_name = NoUploadJob.name

          refute_predicate dirmon_entry, :valid?
          assert_equal ["DirmonEntryTest::NoUploadJob must implement any one of: :upload :upload_file_name= :full_file_name= instance methods"],
                       dirmon_entry.errors[:job_class_name]
        end
      end

      describe "properties" do
        it "are valid" do
          dirmon_entry.properties = {user_id: 123}

          assert_predicate dirmon_entry, :valid?, dirmon_entry.errors.messages.ai
        end

        it "not valid" do
          dirmon_entry.properties = {blah: 123}

          refute_predicate dirmon_entry, :valid?
          assert_equal ["Unknown Property: Attempted to set a value for :blah which is not allowed on the job DirmonEntryTest::TestJob"], dirmon_entry.errors[:properties], dirmon_entry.errors.messages.ai
        end

        it "rejects category properties for a job without categories" do
          dirmon_entry.properties = {output_categories: [{name: "main"}]}

          refute_predicate dirmon_entry, :valid?
          assert_equal ["Unknown Property: Attempted to set a value for :output_categories which is not allowed on the job DirmonEntryTest::TestJob"],
                       dirmon_entry.errors[:properties]
        end

        describe "of a batch job" do
          before do
            dirmon_entry.job_class_name = "DirmonEntryTest::BatchTestJob"
          end

          it "rejects unknown category properties" do
            dirmon_entry.properties = {input_categories: [{name: "main", not_a_category_field: 1}]}

            refute_predicate dirmon_entry, :valid?
            assert(dirmon_entry.errors[:properties].any? { |m| m.include?("not_a_category_field") },
                   dirmon_entry.errors.messages.ai)
          end

          it "allows valid category values" do
            dirmon_entry.properties = {
              input_categories:  [{name: "main", encoding: "Windows-1252", invalid_characters: "raise"}],
              output_categories: [{"name" => "main", "encoding" => "ISO-8859-1"}]
            }

            assert_predicate dirmon_entry, :valid?, dirmon_entry.errors.messages.ai
          end

          it "rejects an input category encoding that is not valid" do
            dirmon_entry.properties = {input_categories: [{name: "main", encoding: "UTF-16"}]}

            refute_predicate dirmon_entry, :valid?
            assert_equal(
              ["Input category main: Encoding \"UTF-16\" writes a byte order mark in front of each piece of text, " \
               "so name its byte order, such as UTF-16LE"],
              dirmon_entry.errors[:properties]
            )
          end

          it "rejects an output category encoding that is not valid" do
            dirmon_entry.properties = {output_categories: [{"name" => "main", "encoding" => "Nope"}]}

            refute_predicate dirmon_entry, :valid?
            assert_equal(["Output category main: Encoding \"Nope\" is not an encoding that Ruby knows, such as Windows-1252"],
                         dirmon_entry.errors[:properties])
          end

          it "rejects invalid_characters that are not valid" do
            dirmon_entry.properties = {input_categories: [{name: "main", invalid_characters: "ignore"}]}

            refute_predicate dirmon_entry, :valid?
            assert_equal(["Input category main: Invalid characters is not included in the list"],
                         dirmon_entry.errors[:properties])
          end

          it "rejects a category that the job does not define" do
            dirmon_entry.properties = {output_categories: [{name: "other"}]}

            refute_predicate dirmon_entry, :valid?
            assert(dirmon_entry.errors[:properties].any? { |m| m.include?("other") }, dirmon_entry.errors.messages.ai)
          end
        end
      end
    end

    describe "with valid entry" do
      let :file do
        file = Tempfile.new("archive")
        File.write(file.path, "Hello World")
        file
      end

      let :file_name do
        file.path
      end

      let :iopath do
        IOStreams.path(file_name)
      end

      after do
        file.delete
        RocketJob::Jobs::DirmonJob.delete_all
      end

      describe "#each" do
        it "without archive path" do
          dirmon_entry.archive_directory = nil
          files                          = []
          dirmon_entry.each { |file_name| files << file_name }

          assert_nil dirmon_entry.archive_directory
          assert_equal 1, files.count
          assert_equal IOStreams.path("test/files/text.txt").realpath, files.first
        end

        it "with archive path" do
          files = []
          dirmon_entry.each { |file_name| files << file_name }

          assert_equal 1, files.count
          assert_equal IOStreams.path("test/files/text.txt").realpath, files.first
        end

        it "with case-insensitive pattern" do
          skip "Failing on Github Actions right now" if ENV["GITHUB_ACTIONS"]

          dirmon_entry.pattern = "test/files/**/*.TxT"
          files                = []
          dirmon_entry.each { |file_name| files << file_name }

          assert_equal 1, files.count, -> { IOStreams.path("test/files").children.ai }
          assert_equal IOStreams.path("test/files/text.txt").realpath, files.first
        end

        it "reads paths inside of the whitelist" do
          dirmon_entry.archive_directory = nil
          files                          = []
          dirmon_entry.stub(:whitelist_paths, [IOStreams.path("test/files").realpath.to_s]) do
            dirmon_entry.each { |file_name| files << file_name }
          end

          assert_nil dirmon_entry.archive_directory
          assert_equal 1, files.count
          assert_equal IOStreams.path("test/files/text.txt").realpath, files.first
        end

        it "skips paths outside of the whitelist" do
          dirmon_entry.archive_directory = nil
          files                          = []
          dirmon_entry.stub(:whitelist_paths, [IOStreams.path("test/config").realpath.to_s]) do
            dirmon_entry.each { |file_name| files << file_name }
          end

          assert_nil dirmon_entry.archive_directory
          assert_equal 0, files.count
        end

        it "logs a file outside of the whitelist without the credentials in its url" do
          sftp   = IOStreams.path("sftp://jack:secret@sftp.example.org/files/data.csv")
          events = semantic_logger_events do
            IOStreams.stub(:each_child, ->(_pattern, &block) { block.call(sftp) }) do
              dirmon_entry.stub(:whitelist_paths, ["/var/sftp"]) do
                dirmon_entry.each { |_path| flunk("Must skip a file outside of the whitelist") }
              end
            end
          end

          assert(events.any? { |event| event.message.include?("sftp://sftp.example.org/files/data.csv") })
          refute(events.any? { |event| "#{event.message}#{event.payload}".include?("secret") })
        end

        it "skips a file whose name has a `..` directory, which can leave the whitelisted path that it starts with" do
          # As IOStreams lists the files of the pattern `sftp://sftp.example.org/allowed/../secret/*.csv`.
          sftp = IOStreams.path("sftp://sftp.example.org/allowed/../secret/data.csv")
          IOStreams.stub(:each_child, ->(_pattern, &block) { block.call(sftp) }) do
            dirmon_entry.stub(:whitelist_paths, ["sftp://sftp.example.org/allowed"]) do
              dirmon_entry.each { |_path| flunk("Must skip a file outside of the whitelist") }
            end
          end
        end

        it "checks a file whose name is not valid UTF-8, such as one with a Latin-1 `é`, against the whitelist" do
          path = IOStreams.path("/data/in/caf\xE9.csv".dup.force_encoding(Encoding::UTF_8))

          dirmon_entry.stub(:whitelist_paths, ["/data/in"]) do
            assert dirmon_entry.send(:whitelisted?, path)
          end
          dirmon_entry.stub(:whitelist_paths, ["/data/out"]) do
            refute dirmon_entry.send(:whitelisted?, path)
          end
        end

        it "skips a file that was removed after it was found" do
          removed = IOStreams.path("test/files/removed.txt")
          files   = []
          IOStreams.stub(:each_child, ->(_pattern, &block) { block.call(removed) }) do
            dirmon_entry.each { |file_name| files << file_name }
          end

          assert_empty files
        end

        it "skips a file in a directory whose name only starts with that of a whitelisted directory" do
          Dir.mktmpdir do |dir|
            FileUtils.mkdir_p(["#{dir}/in", "#{dir}/inbox"])
            File.write("#{dir}/inbox/file.txt", "Hello World")
            dirmon_entry.pattern = "#{dir}/inbox/*"
            files                = []
            dirmon_entry.stub(:whitelist_paths, [IOStreams.path("#{dir}/in").realpath.to_s]) do
              dirmon_entry.each { |file_name| files << file_name }
            end

            assert_empty files
          end
        end

        it "reads a file within a whitelisted directory given with a trailing slash" do
          Dir.mktmpdir do |dir|
            FileUtils.mkdir_p("#{dir}/in/2026")
            File.write("#{dir}/in/2026/file.txt", "Hello World")
            dirmon_entry.pattern = "#{dir}/in/**/*"
            files                = []
            dirmon_entry.stub(:whitelist_paths, ["#{IOStreams.path("#{dir}/in").realpath}/"]) do
              dirmon_entry.each { |file_name| files << file_name.basename }
            end

            assert_equal ["file.txt"], files
          end
        end

        it "skips the files in its archive directory, but not a file or directory whose name starts with its name" do
          Dir.mktmpdir do |dir|
            FileUtils.mkdir_p(["#{dir}/archive", "#{dir}/archive_2026"])
            %w[archive/1_orders.csv archive_2026/orders.csv archived_orders.csv orders.csv].each do |name|
              File.write("#{dir}/#{name}", "Hello World")
            end
            dirmon_entry.pattern           = "#{dir}/**/*"
            dirmon_entry.archive_directory = "archive"
            files                          = []
            dirmon_entry.each { |file_name| files << file_name.to_s.delete_prefix("#{File.realpath(dir)}/") }

            assert_equal %w[archive_2026/orders.csv archived_orders.csv orders.csv], files.sort
          end
        end

        it "skips the files in a sub-directory of its archive directory" do
          Dir.mktmpdir do |dir|
            FileUtils.mkdir_p(["#{dir}/in/archive/2026", "#{dir}/in/east/archive/old"])
            %w[in/orders.csv in/archive/2026/1_orders.csv in/east/archive/old/2_orders.csv in/east/orders.csv].each do |name|
              File.write("#{dir}/#{name}", "Hello World")
            end
            dirmon_entry.pattern           = "#{dir}/in/**/*"
            dirmon_entry.archive_directory = "archive"
            files                          = []
            dirmon_entry.each { |file_name| files << file_name.to_s.delete_prefix("#{File.realpath(dir)}/") }

            assert_equal %w[in/east/orders.csv in/orders.csv], files.sort
          end
        end

        it "skips the files that it archived to a relative archive directory beside their own directory" do
          Dir.mktmpdir do |dir|
            FileUtils.mkdir_p(["#{dir}/in/east", "#{dir}/in/archive"])
            # Where `../archive` puts the file `in/east/orders.csv` once it is archived: `in/east/../archive`.
            %w[in/orders.csv in/east/orders.csv in/archive/1_orders.csv].each do |name|
              File.write("#{dir}/#{name}", "Hello World")
            end
            dirmon_entry.pattern           = "#{dir}/in/**/*"
            dirmon_entry.archive_directory = "../archive"
            files                          = []
            dirmon_entry.each { |file_name| files << file_name.to_s.delete_prefix("#{File.realpath(dir)}/") }

            assert_equal %w[in/east/orders.csv in/orders.csv], files.sort
          end
        end

        %w[. ..].each do |archive_directory|
          it "reads the files of the directory that it starts in, when its archive directory names none: #{archive_directory}" do
            Dir.mktmpdir do |dir|
              File.write("#{dir}/orders.csv", "Hello World")
              dirmon_entry.pattern           = "#{dir}/*"
              dirmon_entry.archive_directory = archive_directory
              files                          = []
              dirmon_entry.each { |file_name| files << file_name.basename }

              assert_equal %w[orders.csv], files
            end
          end
        end

        it "reads the files below a directory with the name of its archive directory further up" do
          Dir.mktmpdir do |dir|
            FileUtils.mkdir_p("#{dir}/archive/incoming/archive")
            File.write("#{dir}/archive/incoming/orders.csv", "Hello World")
            File.write("#{dir}/archive/incoming/archive/1_orders.csv", "Hello World")
            dirmon_entry.pattern           = "#{dir}/archive/incoming/**/*"
            dirmon_entry.archive_directory = "archive"
            files                          = []
            dirmon_entry.each { |file_name| files << file_name.to_s.delete_prefix("#{File.realpath(dir)}/") }

            assert_equal %w[archive/incoming/orders.csv], files
          end
        end

        describe "of an SFTP pattern with a user name, whose files IOStreams lists without it" do
          # Returns [Array<String>] the files that the entry yields of the supplied files, which IOStreams lists.
          def files_of(*names)
            listed = names.map { |name| IOStreams.path("sftp://sftp.example.org#{name}", username: "acme") }
            files  = []
            IOStreams.stub(:each_child, ->(_pattern, &block) { listed.each { |path| block.call(path) } }) do
              dirmon_entry.each { |path| files << path.path }
            end
            files
          end

          {
            "sftp://acme@sftp.example.org/archive/in/**/*"        => "/archive/in",
            "sftp://acme@sftp.example.org/archive/my%20in/**/*.*" => "/archive/my in"
          }.each_pair do |pattern, directory|
            it "skips only its archived files, though it starts within a directory named as its archive directory: #{pattern}" do
              dirmon_entry.pattern           = pattern
              dirmon_entry.archive_directory = "archive"

              assert_equal ["#{directory}/orders.csv"], files_of("#{directory}/orders.csv", "#{directory}/archive/1_orders.csv")
            end
          end

          it "skips the files in an absolute archive directory with the user name" do
            dirmon_entry.pattern           = "sftp://acme@sftp.example.org/in/**/*"
            dirmon_entry.archive_directory = "sftp://acme@sftp.example.org/in/done"

            assert_equal ["/in/orders.csv"], files_of("/in/orders.csv", "/in/done/1_orders.csv")
          end

          it "reads the files within a whitelisted url with the user name, but not those in a directory that only starts with its name" do
            dirmon_entry.pattern           = "sftp://acme@sftp.example.org/**/*.csv"
            dirmon_entry.archive_directory = "archive"
            files                          = dirmon_entry.stub(:whitelist_paths, ["sftp://acme@sftp.example.org/in"]) do
              files_of("/in/orders.csv", "/in/east/orders.csv", "/inbox/orders.csv")
            end

            assert_equal ["/in/orders.csv", "/in/east/orders.csv"], files
          end

          it "logs a file outside of the whitelist without the credentials of the whitelisted urls" do
            dirmon_entry.pattern = "sftp://acme@sftp.example.org/out/*.csv"
            events               = semantic_logger_events do
              dirmon_entry.stub(:whitelist_paths, ["sftp://acme:secret@sftp.example.org/in"]) do
                assert_empty files_of("/out/orders.csv")
              end
            end

            assert(events.any? { |event| event.message.include?("whitelisted paths: sftp://sftp.example.org/in") },
                   -> { events.map(&:message).ai })
            refute(events.any? { |event| "#{event.message}#{event.payload}".include?("secret") })
          end
        end

        it "skips the files in an absolute archive directory, but not in a directory whose name starts with its name" do
          Dir.mktmpdir do |dir|
            dir = File.realpath(dir)
            FileUtils.mkdir_p(["#{dir}/done", "#{dir}/done_2026"])
            File.write("#{dir}/done/1_orders.csv", "Hello World")
            File.write("#{dir}/done_2026/orders.csv", "Hello World")
            dirmon_entry.pattern           = "#{dir}/**/*"
            dirmon_entry.archive_directory = "#{dir}/done"
            files                          = []
            dirmon_entry.each { |file_name| files << file_name.to_s.delete_prefix("#{dir}/") }

            assert_equal %w[done_2026/orders.csv], files
          end
        end

        describe "a file that is a symbolic link" do
          # Yields the real path of a new directory with the directories `in` and `elsewhere`, and the file
          # `in/orders.csv`.
          def in_directory
            Dir.mktmpdir do |dir|
              dir = File.realpath(dir)
              FileUtils.mkdir_p(["#{dir}/in", "#{dir}/elsewhere"])
              File.write("#{dir}/in/orders.csv", "Hello World")
              dirmon_entry.pattern = "#{dir}/in/*"
              yield(dir)
            end
          end

          it "is skipped, with a warning, rather than the file that it refers to, which can be anywhere" do
            in_directory do |dir|
              File.write("#{dir}/elsewhere/secret.csv", "Hello World")
              File.symlink("#{dir}/elsewhere/secret.csv", "#{dir}/in/link.csv")
              files  = []
              events = semantic_logger_events { dirmon_entry.each { |file_name| files << file_name.to_s } }

              assert_equal ["#{dir}/in/orders.csv"], files
              assert(events.any? { |event| event.level == :warn && event.message.include?("#{dir}/in/link.csv") },
                     -> { events.map(&:message).ai })
            end
          end

          it "is skipped, with a warning, when it refers to nothing" do
            in_directory do |dir|
              File.symlink("#{dir}/elsewhere/removed.csv", "#{dir}/in/link.csv")
              files  = []
              events = semantic_logger_events { dirmon_entry.each { |file_name| files << file_name.to_s } }

              assert_equal ["#{dir}/in/orders.csv"], files
              assert(events.any? { |event| event.level == :warn && event.message.include?("#{dir}/in/link.csv") },
                     -> { events.map(&:message).ai })
            end
          end
        end

        it "reads the files of a directory that it reaches through a symbolic link" do
          Dir.mktmpdir do |dir|
            real = File.join(File.realpath(dir), "real")
            FileUtils.mkdir_p(real)
            File.write("#{real}/orders.csv", "Hello World")
            File.symlink(real, File.join(File.realpath(dir), "link"))
            dirmon_entry.pattern = "#{File.realpath(dir)}/link/*"
            files                = []
            dirmon_entry.each { |file_name| files << file_name.to_s }

            assert_equal ["#{real}/orders.csv"], files
          end
        end

        it "skips the files in an absolute archive directory that it reaches through a symbolic link" do
          Dir.mktmpdir do |dir|
            real = File.join(File.realpath(dir), "real")
            link = File.join(File.realpath(dir), "link")
            FileUtils.mkdir_p("#{real}/done")
            File.write("#{real}/done/1_orders.csv", "Hello World")
            File.write("#{real}/orders.csv", "Hello World")
            File.symlink(real, link)
            dirmon_entry.pattern           = "#{link}/**/*"
            dirmon_entry.archive_directory = "#{link}/done"
            files                          = []
            dirmon_entry.each { |file_name| files << file_name.basename }

            assert_equal %w[orders.csv], files
          end
        end
      end

      describe "#later" do
        let :removed_from_http do
          path      = IOStreams.path("https://example.org/files/removed.csv")
          not_found = IOStreams::Errors::NotFound.tag(
            IOStreams::Errors::CommunicationsFailure.new("404 Not Found"), path.display_name
          )
          path.define_singleton_method(:move_to) { |_target| raise not_found }
          path.define_singleton_method(:exist?) { false }
          path
        end

        it "enqueues job" do
          job = dirmon_entry.later(iopath)

          assert created_job = RocketJob::Jobs::UploadFileJob.last
          assert_equal job.id, created_job.id
          assert_predicate job, :queued?
        end

        it "names the downstream job in its entry as downstream_job_id, apart from the job_id tag of the job running it" do
          job     = nil
          events  = semantic_logger_events { job = dirmon_entry.later(iopath) }
          created = events.find { |event| event.message == "Created RocketJob::Jobs::UploadFileJob" }

          assert_equal job.job_id.to_s, created.payload[:downstream_job_id]
          assert_equal job.id.to_s, created.payload[:upload_job_id]
          refute created.payload.key?(:job_id)
        end

        it "leaves the file where it is when an UploadFileJob cannot start the job class" do
          # Such as a class that changed after the entry was saved.
          dirmon_entry.job_class_name = NoUploadJob.name
          error = assert_raises(ArgumentError) { dirmon_entry.later(iopath) }

          assert_includes error.message, "must implement any one of"
          assert_path_exists file_name
          assert_equal 0, RocketJob::Jobs::UploadFileJob.count
        end

        it "leaves the file where it is when the job class cannot be built from the saved properties" do
          # Such as a category that the job class does not define, saved by Rocket Job 7.2, which did not check it.
          entry = batch_dirmon_entry
          RocketJob::DirmonEntry.collection.update_one(
            {_id: entry.id}, {"$set" => {"properties.output_categories" => [{"name" => "other"}]}}
          )
          entry = RocketJob::DirmonEntry.find(entry.id)
          error = assert_raises(ArgumentError) { entry.later(iopath) }

          assert_includes error.message, "other"
          assert_path_exists file_name
          assert_equal 0, RocketJob::Jobs::UploadFileJob.count
        end

        it "leaves a file that it may not move, such as in a directory that is not writable" do
          skip "Root can move any file" if Process.uid.zero?

          Dir.mktmpdir do |dir|
            path = File.join(dir, "file.txt")
            File.write(path, "Hello World")
            File.chmod(0o555, dir)

            assert_nil dirmon_entry.later(IOStreams.path(path))
            assert_path_exists path
            assert_equal 0, RocketJob::Jobs::UploadFileJob.count
            assert_empty Dir.glob(File.join(archive_directory, "*_file.txt"))
          ensure
            File.chmod(0o755, dir)
          end
        end

        it "fails when it may not write to the archive directory" do
          skip "Root can write to any directory" if Process.uid.zero?

          Dir.mktmpdir do |archive|
            File.chmod(0o555, archive)
            dirmon_entry.archive_directory = archive

            assert_raises(IOStreams::Errors::PermissionDenied) { dirmon_entry.later(iopath) }
            assert_path_exists file_name
            assert_equal 0, RocketJob::Jobs::UploadFileJob.count
          ensure
            File.chmod(0o755, archive)
          end
        end

        it "leaves a file in a directory that it may not write to, which holds the default archive directory" do
          skip "Root can move any file" if Process.uid.zero?

          Dir.mktmpdir do |dir|
            path = File.join(dir, "file.txt")
            File.write(path, "Hello World")
            File.chmod(0o555, dir)
            dirmon_entry.archive_directory = RocketJob::DirmonEntry.default_archive_directory

            assert_nil dirmon_entry.later(IOStreams.path(path))
            assert_path_exists path
            assert_equal 0, RocketJob::Jobs::UploadFileJob.count
          ensure
            File.chmod(0o755, dir)
          end
        end

        it "fails when it may not write to a relative archive directory that exists" do
          skip "Root can write to any directory" if Process.uid.zero?

          Dir.mktmpdir do |dir|
            path    = File.join(dir, "file.txt")
            archive = File.join(dir, "archive")
            File.write(path, "Hello World")
            FileUtils.mkdir(archive)
            File.chmod(0o555, archive)
            dirmon_entry.archive_directory = "archive"

            assert_raises(IOStreams::Errors::PermissionDenied) { dirmon_entry.later(IOStreams.path(path)) }
            assert_path_exists path
          ensure
            File.chmod(0o755, archive)
          end
        end

        it "fails when it may not write to a directory that exists between the file's and a relative archive directory" do
          skip "Root can write to any directory" if Process.uid.zero?

          Dir.mktmpdir do |dir|
            path    = File.join(dir, "file.txt")
            archive = File.join(dir, "archive")
            File.write(path, "Hello World")
            FileUtils.mkdir(archive)
            File.chmod(0o555, archive)
            dirmon_entry.archive_directory = "archive/2026"

            assert_raises(IOStreams::Errors::PermissionDenied) { dirmon_entry.later(IOStreams.path(path)) }
            assert_path_exists path
          ensure
            File.chmod(0o755, archive)
          end
        end

        it "leaves a file in a directory that may not hold a nested relative archive directory" do
          skip "Root can move any file" if Process.uid.zero?

          Dir.mktmpdir do |dir|
            path = File.join(dir, "file.txt")
            File.write(path, "Hello World")
            File.chmod(0o555, dir)
            dirmon_entry.archive_directory = "archive/2026"

            assert_nil dirmon_entry.later(IOStreams.path(path))
            assert_path_exists path
          ensure
            File.chmod(0o755, dir)
          end
        end

        it "leaves a file in a directory that may not hold a relative archive directory written with ./" do
          skip "Root can move any file" if Process.uid.zero?

          Dir.mktmpdir do |dir|
            path = File.join(dir, "file.txt")
            File.write(path, "Hello World")
            File.chmod(0o555, dir)
            dirmon_entry.archive_directory = "./archive/"

            assert_nil dirmon_entry.later(IOStreams.path(path))
            assert_path_exists path
          ensure
            File.chmod(0o755, dir)
          end
        end

        it "leaves a file that its storage may not delete, such as on S3 or SFTP" do
          sftp   = IOStreams.path("sftp://jack:secret@sftp.example.org/files/data.csv")
          denied = IOStreams::Errors::PermissionDenied.tag(RuntimeError.new("Permission denied"), sftp.display_name)
          sftp.define_singleton_method(:move_to) { |_target| raise denied }

          assert_nil dirmon_entry.later(sftp)
          assert_equal 0, RocketJob::Jobs::UploadFileJob.count
        end

        it "archives the file for a job class that this server does not load, for the UploadFileJob to start" do
          dirmon_entry.job_class_name = "Not::Loaded::Here"
          job = dirmon_entry.later(iopath)

          assert_predicate job, :persisted?
          refute_path_exists file_name
        end

        it "sets attributes" do
          job = dirmon_entry.later(iopath)

          upload_file_name = IOStreams.path(archive_directory).join("#{job.job_id}_#{File.basename(file_name)}").to_s

          assert_equal dirmon_entry.job_class_name, job.job_class_name
          assert_equal dirmon_entry.properties, job.properties
          assert_equal upload_file_name, job.upload_file_name.to_s
          assert_equal "#{dirmon_entry.name}: #{iopath.basename}", job.description
          assert_equal iopath.display_name, job.original_file_name
          assert job.job_id
        end

        it "records and logs the original file name without the credentials in its url" do
          sftp = IOStreams.path("sftp://jack:secret@sftp.example.org/files/data.csv")
          sftp.define_singleton_method(:move_to) do |target|
            target.write("data")
            target
          end

          job    = nil
          events = semantic_logger_events { job = dirmon_entry.later(sftp) }

          assert_equal "sftp://sftp.example.org/files/data.csv", job.original_file_name
          refute(events.any? { |event| "#{event.message}#{event.payload}".include?("secret") })
        end

        it "records the archived SFTP file, rather than where it was found, as the file to upload" do
          dirmon_entry.archive_directory = "archive"
          # The file as IOStreams lists it, see IOStreams::Paths::SFTP#each_child, with its credentials kept apart.
          sftp = IOStreams.path("sftp://sftp.example.org/files", username: "jack", password: "secret").join("données #1.csv")
          sftp.define_singleton_method(:move_to) { |target| target }

          job      = dirmon_entry.later(sftp)
          uploaded = RocketJob::Jobs::UploadFileJob.find(job.id).upload_file_name

          assert_kind_of IOStreams::Paths::SFTP, uploaded
          assert_equal "/files/archive/#{job.job_id}_données #1.csv", uploaded.path
          assert_equal "sftp.example.org", uploaded.hostname
        end

        describe "an entry that Rocket Job 7 saved with the :hash mode" do
          # Returns [RocketJob::DirmonEntry] the batch entry read from the database, whose input category properties
          # Rocket Job 7 saved with the supplied ones.
          def saved_v7_entry(input_category)
            entry = batch_dirmon_entry
            RocketJob::DirmonEntry.collection.update_one(
              {_id: entry.id}, {"$set" => {"properties.input_categories" => [input_category]}}
            )
            RocketJob::DirmonEntry.find(entry.id)
          end

          it "reads it as validate_rows, which saving the entry saves in place of the mode" do
            entry = saved_v7_entry("format" => "csv", "mode" => "hash")

            assert_equal [{"format" => "csv", "validate_rows" => true}], entry.properties["input_categories"]
            assert_predicate entry, :valid?, -> { entry.errors.full_messages }
            assert_predicate entry, :changed?

            entry.save!
            saved = RocketJob::DirmonEntry.collection.find(_id: entry.id).first

            assert_equal [{"format" => "csv", "validate_rows" => true}], saved["properties"]["input_categories"]
            refute_predicate RocketJob::DirmonEntry.find(entry.id), :changed?
          end

          it "starts its jobs with validate_rows" do
            job = saved_v7_entry("format" => "csv", "mode" => "hash").later(iopath)

            assert_equal [{"format" => "csv", "validate_rows" => true}], job.properties["input_categories"]
            assert BatchTestJob.from_properties(job.properties).input_category.validate_rows
          end

          it "drops the :hash mode without a format, which had no effect" do
            entry = saved_v7_entry("encoding" => "Windows-1252", "mode" => "hash")

            assert_equal [{"encoding" => "Windows-1252"}], entry.properties["input_categories"]
            assert_predicate entry, :valid?, -> { entry.errors.full_messages }
          end
        end

        it "skips a file that was removed after it was found" do
          assert_nil dirmon_entry.later(IOStreams.path("test/files/removed.txt"))
          assert_equal 0, RocketJob::Jobs::UploadFileJob.count
        end

        describe "a file whose name is not ASCII" do
          # Returns the path of a file with the supplied name, which is moved to the archive like a real file.
          def file_named(name)
            path = IOStreams.path("/tmp/dirmon_in").join(name)
            path.define_singleton_method(:move_to) do |target|
              target.write("data")
              target
            end
            path
          end

          it "archives a file whose name is not valid UTF-8 under a name that can be saved" do
            job = dirmon_entry.later(file_named("caf\xE9.csv".b))

            assert_equal "#{job.job_id}_caf�.csv", job.upload_file_name.basename
            assert_equal "data", job.upload_file_name.read
            assert_equal "/tmp/dirmon_in/caf\\xE9.csv", job.original_file_name
            assert_equal "Test: caf\\xE9.csv", job.description
            assert_predicate job.reload, :queued?
          end

          it "archives a file whose name SFTP lists as binary under its own name" do
            job = dirmon_entry.later(file_named("café.csv".b))

            assert_equal "#{job.job_id}_café.csv", job.upload_file_name.basename
            assert_equal "/tmp/dirmon_in/café.csv", job.original_file_name
            assert_equal "Test: café.csv", job.description
          end

          it "names the file by its path when it has no display name, so that each file has a name of its own" do
            path = file_named("caf\xE9.csv.gz".b)
            path.define_singleton_method(:display_name) { raise(ArgumentError, "invalid byte sequence in UTF-8") }

            assert_equal "/tmp/dirmon_in/caf\\xE9.csv.gz", dirmon_entry.file_display_name(path)
            assert_equal "/tmp/dirmon_in/caf\\xE9.csv.gz", dirmon_entry.later(path).original_file_name
          end

          it "replaces each byte of a UTF-8 name that is not valid" do
            name = Struct.new(:basename).new("caf\xE9.csv")

            assert_equal "caf�.csv", dirmon_entry.send(:archive_file_name, name)
          end
        end

        it "skips a file that was removed from S3, SFTP or HTTP after it was found" do
          assert_nil dirmon_entry.later(removed_from_http)
          assert_equal 0, RocketJob::Jobs::UploadFileJob.count
        end

        it "raises when the archive path is not found" do
          not_found = IOStreams::Errors::NotFound.tag(
            RuntimeError.new("The specified bucket does not exist"), "s3://archive-bucket/archive"
          )

          iopath.stub(:move_to, ->(_target) { raise not_found }) do
            assert_raises(IOStreams::Errors::NotFound) { dirmon_entry.later(iopath) }
          end

          assert_equal 0, RocketJob::Jobs::UploadFileJob.count
        end

        it "enqueues batch job" do
          job = batch_dirmon_entry.later(iopath)

          assert created_job = RocketJob::Jobs::UploadFileJob.last
          assert_equal job.id, created_job.id
          assert_predicate job, :queued?
        end

        it "sets batch attributes" do
          job = batch_dirmon_entry.later(iopath)

          upload_file_name = IOStreams.path(archive_directory).join("#{job.job_id}_#{File.basename(file_name)}").to_s

          assert_equal batch_dirmon_entry.job_class_name, job.job_class_name
          assert_equal batch_dirmon_entry.properties, job.properties
          assert_equal upload_file_name, job.upload_file_name.to_s
          assert_equal "#{batch_dirmon_entry.name}: #{iopath.basename}", job.description
          assert_equal iopath.display_name, job.original_file_name
          assert job.job_id
        end
      end

      describe "#archive_iopath" do
        it "with fully qualified archive directory" do
          assert_equal archive_path.to_s, dirmon_entry.send(:archive_iopath, iopath).to_s
        end

        describe "with relative" do
          let :archive_directory do
            "my_archive/files"
          end

          it "archive directory" do
            archive_dir = iopath.directory.join(archive_directory)

            assert_equal archive_dir.to_s, dirmon_entry.send(:archive_iopath, iopath).to_s
          end
        end

        it "has a default archive directory" do
          e = RocketJob::DirmonEntry.new(
            pattern:        "test/files/**/*",
            job_class_name: "RocketJob::Jobs::DirmonJob"
          )

          assert_equal "archive", e.archive_directory
        end
      end
    end
  end
end

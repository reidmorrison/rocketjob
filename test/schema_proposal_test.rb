require_relative "test_helper"

class SchemaProposalTest < Minitest::Test
  class ProposalJob < RocketJob::Job
    include RocketJob::Batch

    self.destroy_on_complete = false

    def perform(record)
      record
    end
  end

  # Defines a category with deprecated options, without the deprecation warning, as a saved category holds them.
  class DeprecatedJob < RocketJob::Job
    include RocketJob::Batch

    self.destroy_on_complete = false

    def perform(record)
      record
    end
  end

  # A job without categories, whose saved jobs propose no schemas.
  class SimpleJob < RocketJob::Job
    def perform
    end
  end

  # Raises the error that it names when it is read back, as the after_initialize of an application's job can.
  class RaisingJob < RocketJob::Job
    include RocketJob::Batch

    field :raises, type: String

    after_initialize :raise_named_error, unless: :new_record?

    def perform
    end

    private

    def raise_named_error
      raise(Object.const_get(raises), "raised as it is read") if raises
    end
  end

  # A header with mixed case, spaces and punctuation, and a column that allowed_columns leaves out.
  CSV = "First Name,Last-Name,Zip Code,Extra\nJack,Jones,12345,x\nJill,,54321,y\n".freeze

  describe RocketJob::SchemaProposal do
    def input(**)
      RocketJob::Category::Input.new(**)
    end

    def proposal(category)
      category.schema_proposal("ProposalJob, #{category.class.name.demodulize.downcase} category main")
    end

    # Returns [Array<String>] how the proposal for the category reads the data differently from the category, written
    # to a file with the extension of the supplied file name.
    def dry_run(category, data, file_name: "people.csv")
      IOStreams.temp_file("schema_proposal", File.extname(file_name)) do |path|
        path.write(data)
        proposal(category).dry_run(path.to_s)
      end
    end

    before do
      RocketJob::Job.delete_all
      RocketJob::DirmonEntry.delete_all
    end

    describe "an input category" do
      it "proposes nothing without a deprecated option" do
        assert_nil proposal(input(format: :csv))
        assert_nil proposal(input(format: :csv, schema: {"fields" => [{"name" => "name"}]}))
      end

      it "replaces allowed_columns with the fields they allow, keyed as before" do
        category = input(format: :csv, allowed_columns: %w[first_name zip_code])

        assert_equal(
          {
            "allowed_columns" => nil,
            "schema"          => {
              "fieldsMatch" => "superset",
              "fields"      => [{"name" => "first_name"}, {"name" => "zip_code"}],
              "keyType"     => "cleansed"
            }
          },
          proposal(category).changes
        )
      end

      it "reads a file as allowed_columns with skip_unknown did" do
        category = input(format: :csv, allowed_columns: %w[first_name last_name zip_code], skip_unknown: true)

        assert_equal "partial", proposal(category).schema["fieldsMatch"]
        assert_empty dry_run(category, CSV)
      end

      it "reads a file as required_columns with allowed_columns did" do
        category = input(format: :csv, allowed_columns: %w[first_name last_name zip_code], required_columns: %w[zip_code],
                         skip_unknown: true)

        assert_includes proposal(category).schema["fields"],
                        {"name" => "zip_code", "constraints" => {"required" => true}, "allowBlank" => true}
        assert_empty dry_run(category, CSV)
      end

      it "keeps every other column for required_columns alone, after the fields" do
        category = input(format: :csv, required_columns: %w[zip_code])
        schema   = proposal(category).schema

        assert_equal %w[subset keep cleansed], schema.values_at("fieldsMatch", "extraColumns", "keyType")
        assert_equal [
          "Record 1: keys in another order: [\"zip_code\", \"first_name\", \"last_name\", \"extra\"] rather than " \
          "[\"first_name\", \"last_name\", \"zip_code\", \"extra\"]",
          "Record 2: keys in another order: [\"zip_code\", \"first_name\", \"last_name\", \"extra\"] rather than " \
          "[\"first_name\", \"last_name\", \"zip_code\", \"extra\"]"
        ], dry_run(category, CSV)
      end

      it "reads a file as header_cleanser :none did, keeping every column as it is named" do
        category = input(format: :csv, header_cleanser: :none)

        assert_equal({"fieldsMatch" => "subset", "extraColumns" => "keep", "fields" => []}, proposal(category).schema)
        assert_empty dry_run(category, CSV)
      end

      it "removes the restrictions that header_cleanser :none ignored" do
        category = input(format: :csv, header_cleanser: :none, allowed_columns: %w[first_name], skip_unknown: true)
        proposal = proposal(category)

        assert_equal({"fieldsMatch" => "subset", "extraColumns" => "keep", "fields" => []}, proposal.schema)
        assert_match(/7.0 did not apply allowed_columns, skip_unknown with header_cleanser :none/, proposal.notes.first)
        assert_empty dry_run(category, CSV)
      end

      it "reads a file without a header row as its columns did, uncleansed, skipping a nil column" do
        category = input(format: :csv, columns: ["Name", nil, "Zip Code"])

        assert_equal(
          {
            "header" => false,
            "fields" => [{"name" => "Name"}, {"name" => "column_2", "skip" => true}, {"name" => "Zip Code"}]
          },
          proposal(category).schema
        )
        assert_empty dry_run(category, "Jack,x,12345\nJill,y,54321\n")
      end

      it "removes the restrictions that the columns of a file without a header row ignored" do
        category = input(format: :csv, columns: %w[name zip extra], allowed_columns: %w[name zip], skip_unknown: true)
        proposal = proposal(category)

        assert_equal(%w[name zip extra], proposal.schema["fields"].map { |field| field["name"] })
        assert_match(/to the columns of a file without a header row/, proposal.notes.first)
        assert_empty dry_run(category, "Jack,12345,x\nJill,54321,y\n")
      end

      it "removes the restrictions that JSON records ignored, without a schema" do
        category = input(format: :json, allowed_columns: %w[first_name], required_columns: %w[missing])
        proposal = proposal(category)

        assert_nil proposal.schema
        assert_equal({"allowed_columns" => nil, "required_columns" => nil}, proposal.changes)
        assert_match(/7.0 did not apply allowed_columns, required_columns to JSON records/, proposal.notes.first)
        assert_empty dry_run(category, %({"First Name":"Jack","Zip Code":"12345"}\n), file_name: "people.json")
      end

      it "says that format :auto restricted CSV files but not JSON files" do
        proposal = proposal(input(format: :auto, allowed_columns: %w[first_name], skip_unknown: true))

        assert(proposal.notes.any? { |note| note.start_with?("With format :auto, 7.0 applied") })
      end

      it "finds, with a dry run, a field that 7.0 cleansed without its letters that are not ASCII" do
        category = input(format: :csv, allowed_columns: %w[prnom zip_code], skip_unknown: true)

        assert(proposal(category).notes.any? { |note| note.include?("such as prnom for Prénom") })
        assert_equal ["Record 1: keys no longer read: [\"prnom\"]"], dry_run(category, "Prénom,Zip Code\nJosé,12345\n")
      end

      it "removes skip_unknown, which did nothing without allowed_columns" do
        proposal = proposal(input(format: :csv, skip_unknown: true))

        assert_equal({"skip_unknown" => false}, proposal.changes)
      end

      it "removes the column options of a category without a format, which had no effect" do
        proposal = proposal(input(allowed_columns: %w[a]))

        assert_equal({"allowed_columns" => nil}, proposal.changes)
        assert_match(/Without a format/, proposal.notes.first)
      end

      it "replaces the :array mode with :line" do
        assert_equal({"mode" => :line}, proposal(input(format: :csv, mode: :array)).changes)
      end

      it "replaces the :hash mode with a schema by validate_rows, since it parsed every line when a file was uploaded" do
        category = input(format: :csv, mode: :hash, schema: {"fields" => [{"name" => "name"}]})

        assert_equal({"mode" => :line, "validate_rows" => true}, proposal(category).changes)
      end

      it "replaces the :hash mode without a schema by :line, since it had no effect" do
        assert_equal({"mode" => :line}, proposal(input(format: :csv, mode: :hash)).changes)
      end

      it "keeps validate_rows when it is set with the :hash mode" do
        category = input(format: :csv, mode: :hash, validate_rows: false, schema: {"fields" => [{"name" => "name"}]})

        assert_equal({"mode" => :line}, proposal(category).changes)
      end

      it "replaces a fixed width layout, reading its files as it did" do
        layout   = {layout: [{size: 4, key: "name"}, {size: 5, key: "zip", type: :integer}]}
        category = input(format: :fixed, format_options: layout)

        assert_equal(
          [{"name" => "name", "type" => "string", "width" => 4, "truncate" => true},
           {"name" => "zip", "type" => "integer", "width" => 5}],
          proposal(category).schema["fields"]
        )
        assert_empty dry_run(category, "Jack12345\nJill54321\n", file_name: "people.txt")
      end

      it "keeps the Symbol keys of a layout" do
        category = input(format: :fixed, format_options: {layout: [{size: 4, key: :name}, {size: 5, key: :zip}]})

        assert_equal "symbol", proposal(category).schema["keyType"]
        assert_empty dry_run(category, "Jack12345\n", file_name: "people.txt")
      end

      it "skips the fields of a layout that its columns leave out" do
        layout   = {layout: [{size: 4, key: "name"}, {size: 5, key: "zip"}]}
        category = input(format: :fixed, format_options: layout, columns: %w[name])

        assert_equal({"name" => "zip", "width" => 5, "skip" => true}, proposal(category).schema["fields"].last)
        assert_empty dry_run(category, "Jack12345\n", file_name: "people.txt")
      end

      it "says why a layout cannot be translated, and changes nothing" do
        category = input(format: :fixed, format_options: {layout: [{size: 2, key: :a}, {size: 2, key: :a}]})
        proposal = proposal(category)

        assert_match(/More than one column of the layout has the key :a/, proposal.error)
        assert_empty proposal.changes
      end

      it "proposes for the columns of JSON records, which 7.0 narrowed the records to" do
        proposal = proposal(input(format: :json, columns: %w[first_name zip]))

        assert_equal({"fieldsMatch" => "partial", "fields" => [{"name" => "first_name"}, {"name" => "zip"}]},
                     proposal.schema)
        assert_match(/7.0 narrowed each record to its columns, matching its keys exactly/, proposal.notes.first)
      end

      it "removes the restrictions of Hash records, which 7.0 did not apply" do
        proposal = proposal(input(format: :hash, allowed_columns: %w[a]))

        assert_nil proposal.schema
        assert_match(/to Hash records/, proposal.notes.first)
      end

      it "keys the records of a layout with Symbol keys and columns by Strings, as 7.0 did" do
        category = input(format: :fixed, format_options: {layout: [{size: 4, key: :name}, {size: 5, key: :zip}]},
                         columns: %w[name])

        assert_nil proposal(category).schema["keyType"]
        assert_empty dry_run(category, "Jack12345\n", file_name: "people.txt")
      end

      it "says why a layout of a format other than fixed width cannot be translated" do
        proposal = proposal(input(format: :csv, format_options: {truncate: false}))

        assert proposal.error
        assert_empty proposal.changes
      end

      it "only removes the deprecated options of a category that already has a schema" do
        category = input(format: :csv, schema: {"fields" => [{"name" => "zip", "type" => "integer"}]})
        category.header_cleanser = :none
        proposal = proposal(category)

        assert_equal({"header_cleanser" => :default}, proposal.changes)
        assert_match(/already has a schema/, proposal.notes.first)
      end

      it "keeps the header row that a saved job's own upload read" do
        category = input(format: :csv, columns: %w[first_name zip_code])

        assert_nil category.schema_proposal("ProposalJob 1 (queued)", defined: input(format: :csv), uploaded: true)
      end

      it "proposes no schema for the header row of its own upload, whose columns are the same key" do
        category = input(format: :csv, columns: %w[a a b], allowed_columns: %w[a b])
        proposal = category.schema_proposal("ProposalJob 1 (queued)", defined: input(format: :csv), uploaded: true)

        assert_empty proposal.changes
        assert_includes proposal.notes.first,
                        "a header row that the proposed schema cannot read, so that each slice would raise " \
                        "IOStreams::Errors::InvalidHeader: The columns \"a\" and \"a\" are both the field \"a\""
        assert_match(/Let it finish, or abort it, before applying a schema/, proposal.notes.first)
        error = assert_raises(ArgumentError) { proposal.dry_run(StringIO.new("a,b\n1,2\n")) }
        assert_equal "Only a proposal that changes an input category can read a file", error.message
      end

      it "proposes no schema for the header row of its own upload, two of whose columns match one field" do
        # 7.0 cleansed a header row of FirstName,First Name,zip to these columns.
        category = input(format: :csv, columns: %w[firstname first_name zip], required_columns: %w[first_name])
        proposal = category.schema_proposal("ProposalJob 1 (queued)", defined: input(format: :csv), uploaded: true)

        assert_empty proposal.changes
        assert_includes proposal.notes.first,
                        "IOStreams::Errors::InvalidHeader: The columns \"firstname\" and \"first_name\" are both the " \
                        "field \"first_name\""
        assert_match(/Let it finish, or abort it, before applying a schema/, proposal.notes.first)
      end

      it "proposes a schema with the header row of its own upload, whose columns are different keys" do
        category = input(format: :csv, columns: %w[a b], allowed_columns: %w[a b])
        proposal = category.schema_proposal("ProposalJob 1 (queued)", defined: input(format: :csv), uploaded: true)

        assert_equal %w[allowed_columns schema], proposal.changes.keys
        assert_equal %w[a b], proposal.proposed_category.columns
      end

      it "drops columns copied from an earlier upload, when the job class sets none" do
        category = input(format: :csv, columns: ["first_name", nil, "zip_code"])
        proposal = category.schema_proposal("ProposalJob 1 (queued), input category main", defined: input(format: :csv))
        headerless = {
          "header" => false,
          "fields" => [{"name" => "first_name"}, {"name" => "column_2", "skip" => true}, {"name" => "zip_code"}]
        }

        assert_equal({"columns" => nil}, proposal.changes)
        assert_match(/\AIf its columns hold the header row of an earlier upload/, proposal.notes.first)
        assert_includes proposal.notes.first,
                        "If the application set them for a file without a header row, use this schema instead, " \
                        "which reads such a file as they did: #{headerless.inspect}"
      end

      it "drops copied columns that repeat a name, without a schema for a file without a header row, which cannot hold them" do
        category = input(format: :csv, columns: %w[a a b])
        proposal = category.schema_proposal("ProposalJob 1 (queued), input category main", defined: input(format: :csv))

        assert_equal({"columns" => nil}, proposal.changes)
        assert_equal "If its columns hold the header row of an earlier upload, which a scheduled job copies to its " \
                     "next run, they are removed, so that each upload reads the header row of its own file.",
                     proposal.notes.first
      end
    end

    describe "an output category" do
      it "replaces its columns with fields, skipping the other keys" do
        proposal = proposal(RocketJob::Category::Output.new(format: :csv, columns: %w[b a]))

        assert_equal(
          {"columns" => nil, "schema" => {"fieldsMatch" => "subset", "fields" => [{"name" => "b"}, {"name" => "a"}]}},
          proposal.changes
        )
        assert(proposal.notes.any? { |note| note.start_with?("A Time is written in ISO 8601") })
      end

      it "removes the columns of a category without a format, which had no effect" do
        proposal = proposal(RocketJob::Category::Output.new(columns: %w[a]))

        assert_equal({"columns" => nil}, proposal.changes)
        assert_match(/Without a format/, proposal.notes.first)
      end

      it "replaces a fixed width layout" do
        category = RocketJob::Category::Output.new(format: :fixed, format_options: {layout: [{size: 4, key: "name"}]})

        assert_equal [{"name" => "name", "type" => "string", "width" => 4, "truncate" => true}],
                     proposal(category).schema["fields"]
      end

      it "writes what the proposed schema writes" do
        category = RocketJob::Category::Output.new(format: :csv, columns: %w[b a])
        proposed = proposal(category).proposed_category

        assert_equal category.tabular.render({"a" => 1, "b" => 2, "c" => 3}),
                     proposed.tabular.render({"a" => 1, "b" => 2, "c" => 3})
      end

      it "cannot be dry run, nor change its category" do
        assert_raises(ArgumentError) do
          proposal(RocketJob::Category::Output.new(format: :csv, columns: %w[a])).dry_run(StringIO.new("a\n"))
        end
      end
    end

    describe "a job class" do
      include DeprecationWarnings

      # Returns [Class] a new subclass of the supplied job class, with the supplied name.
      def named_job_class(parent, name)
        klass = Class.new(parent)
        klass.define_singleton_method(:name) { name }
        klass
      end

      # Returns [Array] where each schema proposal of the supplied job class is, and the names of its fields.
      def proposed_fields(klass)
        klass.schema_proposals.map { |proposal| [proposal.where, proposal.schema["fields"].map { |field| field["name"] }] }
      end

      it "proposes the schema of each category that it defines" do
        klass = Class.new(DeprecatedJob)
        klass.defined_input_categories  = [input(format: :csv, allowed_columns: %w[a])]
        klass.defined_output_categories = [RocketJob::Category::Output.new(format: :csv, columns: %w[a])]
        klass.define_singleton_method(:name) { "ImportJob" }

        assert_equal ["ImportJob, input category main", "ImportJob, output category main"],
                     klass.schema_proposals.map(&:where)
      end

      it "does not propose again for the categories that a subclass inherits" do
        parent = Class.new(DeprecatedJob)
        parent.defined_input_categories = [input(format: :csv, allowed_columns: %w[a])]
        child = Class.new(parent)

        assert_equal 1, parent.schema_proposals.size
        assert_empty child.schema_proposals
      end

      it "proposes for the categories that a subclass defines under the subclass, and not under its parent" do
        parent = named_job_class(DeprecatedJob, "ParentJob")
        child  = named_job_class(parent, "ChildJob")
        deprecation_warnings(enabled: false) do
          parent.input_category(format: :csv, allowed_columns: %w[a])
          child.input_category(name: :other, format: :csv, allowed_columns: %w[b])
          child.output_category(format: :csv, columns: %w[c])
        end

        assert_equal ["ParentJob, input category main"], parent.schema_proposals.map(&:where)
        assert_equal ["ChildJob, input category other", "ChildJob, output category main"],
                     child.schema_proposals.map(&:where)
      end

      it "proposes for a category that a subclass redefines under each class, with its own options" do
        parent = named_job_class(DeprecatedJob, "ParentJob")
        child  = named_job_class(parent, "ChildJob")
        deprecation_warnings(enabled: false) do
          parent.input_category(format: :csv, allowed_columns: %w[a])
          child.input_category(format: :csv, allowed_columns: %w[b])
        end

        assert_equal [["ParentJob, input category main", %w[a]]], proposed_fields(parent)
        assert_equal [["ChildJob, input category main", %w[b]]], proposed_fields(child)
      end
    end

    describe "#dry_run" do
      it "does not change the path that it reads, and finds text that the schema cannot read" do
        category = input(format: :csv, allowed_columns: %w[first_name zip], skip_unknown: true)
        IOStreams.temp_file("schema_proposal", ".csv") do |path|
          path.write("First Name,Zip\nJos\xE9,123\n".b)
          differences = proposal(category).dry_run(path)

          assert_nil path.setting(:encode)
          assert_equal 1, differences.size
          assert_match(/\ANow raises IOStreams::Errors::InvalidEncoding/, differences.first)
        end
      end

      it "does not list a record that is read the same way, such as a blank line" do
        category = input(format: :csv, allowed_columns: %w[prnom zip_code], skip_unknown: true)

        assert_equal ["Record 1: keys no longer read: [\"prnom\"]", "Record 3: keys no longer read: [\"prnom\"]"],
                     dry_run(category, "Prénom,Zip Code\nJosé,12345\n\nJill,54321\n")
      end

      it "gives both messages of an error that is raised with another message" do
        differences = dry_run(input(format: :csv, required_columns: %w[zip_code]), "Name,Other\nJack,1\n")

        assert_equal 1, differences.size
        assert_match(/\ARaises IOStreams::Errors::InvalidHeader with another message: The header row does not match/,
                     differences.first)
        assert_match(/, rather than: Missing columns after cleansing: zip_code\z/, differences.first)
      end

      it "says when the file cannot be read either way" do
        differences = proposal(input(format: :csv, allowed_columns: %w[a])).dry_run("/no/such/file.csv")

        assert_equal 1, differences.size
        assert_match(/\ARaises Errno::ENOENT, as it does now/, differences.first)
      end
    end

    describe "a saved job" do
      it "proposes for a queued job" do
        job = ProposalJob.new
        job.input_category.allowed_columns = %w[a]
        job.input_category.format          = :csv
        job.save!

        assert_equal ["SchemaProposalTest::ProposalJob #{job.id} (queued), input category main"],
                     RocketJob::Job.find(job.id).schema_proposals.map(&:where)
      end

      it "proposes nothing for the header row that its own upload read" do
        job = ProposalJob.new(state: :running, record_count: 2)
        job.input_category.format  = :csv
        job.input_category.columns = %w[first_name zip_code]

        assert_empty job.schema_proposals
      end

      it "tells a queued job that uploaded a header row whose columns are the same key to finish first" do
        job = ProposalJob.new(record_count: 1)
        job.input_category.format          = :csv
        job.input_category.allowed_columns = %w[a b]
        job.input_category.columns         = %w[a a b]

        proposals = job.schema_proposals

        assert_equal 1, proposals.size
        assert_nil proposals.first.schema
        assert_match(/Let it finish, or abort it, before applying a schema/, proposals.first.notes.first)
      end

      it "tells a running job to finish first" do
        job = ProposalJob.new(state: :running)
        job.input_category.allowed_columns = %w[a]
        job.input_category.format          = :csv

        proposals = job.schema_proposals

        assert_equal 1, proposals.size
        assert_empty proposals.first.changes
        assert_match(/Let it finish/, proposals.first.notes.first)
      end
    end

    describe "a saved job whose categories raise when they are read" do
      it "says so as one proposal, rather than raise" do
        job = ProposalJob.new
        job.input_category.format       = :csv
        job.input_category.skip_unknown = true

        RocketJob::Category::Input.stub_any_instance(:schema_proposal, ->(*) { raise(ArgumentError, "Bad option") }) do
          proposals = job.schema_proposals

          assert_equal ["SchemaProposalTest::ProposalJob #{job.id} (queued)"], proposals.map(&:where)
          assert_equal "Its categories could not be read: ArgumentError: Bad option", proposals.first.error
        end
      end
    end

    describe "a saved job that cannot run again" do
      %i[completed aborted].each do |state|
        it "proposes nothing for a #{state} job" do
          job = ProposalJob.new(state: state)
          job.input_category.allowed_columns = %w[a]
          job.input_category.format          = :csv

          assert_empty job.schema_proposals
        end

        it "proposes nothing for the properties of a #{state} UploadFileJob" do
          properties = {"input_categories" => [{"name" => "main", "format" => "csv", "allowed_columns" => %w[a]}]}
          job        = RocketJob::Jobs::UploadFileJob.new(job_class_name: ProposalJob.name, properties: properties,
                                                          state: state)

          assert_empty job.schema_proposals
        end

        it "proposes nothing for a #{state} OnDemandBatchJob whose code names a deprecated option" do
          job = RocketJob::Jobs::OnDemandBatchJob.new(code: "row", before_code: "upload(file, on_first: 1)", state: state)

          assert_empty job.schema_proposals
        end
      end
    end

    describe "properties" do
      let(:properties) do
        {"input_categories" => [{"name" => "main", "format" => "csv", "allowed_columns" => %w[a], "skip_unknown" => true}]}
      end

      it "of a Dirmon entry are proposed by its job class" do
        entry = RocketJob::DirmonEntry.new(name: "Imports", job_class_name: ProposalJob.name, pattern: "in/*.csv",
                                           archive_directory: "archive", properties: properties)

        proposals = entry.schema_proposals

        assert_equal ["Dirmon entry \"Imports\" #{entry.id}, input category main, in its properties"],
                     proposals.map(&:where)
        assert_equal "partial", proposals.first.schema["fieldsMatch"]
      end

      it "of an UploadFileJob are proposed by its job class" do
        job = RocketJob::Jobs::UploadFileJob.new(job_class_name: ProposalJob.name, properties: properties)

        assert_equal 1, job.schema_proposals.size
      end

      it "naming a category that the job class does not have say so, rather than propose a schema" do
        entry = RocketJob::DirmonEntry.new(
          name:           "Imports",
          job_class_name: ProposalJob.name,
          properties:     {"output_categories" => [{"name" => "other", "format" => "csv", "columns" => %w[a]}]}
        )

        proposal = entry.schema_proposals.first

        assert_equal "Dirmon entry \"Imports\" #{entry.id}, output category other, in its properties", proposal.where
        assert_empty proposal.changes
        assert_match(/\ASchemaProposalTest::ProposalJob has no output category other, so a job cannot be built/,
                     proposal.error)
      end

      it "naming a category that the job class does not have say so, also without a deprecated option" do
        entry = RocketJob::DirmonEntry.new(
          name:           "Imports",
          job_class_name: ProposalJob.name,
          properties:     {"input_categories" => [{"name" => "other", "format" => "csv"}]}
        )

        proposal = entry.schema_proposals.first

        assert_equal "Dirmon entry \"Imports\" #{entry.id}, input category other, in its properties", proposal.where
        assert_match(/\ASchemaProposalTest::ProposalJob has no input category other, so a job cannot be built/,
                     proposal.error)
      end

      it "that the job class raises for say so as one proposal, rather than raise" do
        properties = {"input_categories" => [{"name" => "main", "format" => "csv", "skip_unknown" => true, "no_such_option" => 1}]}
        entry      = RocketJob::DirmonEntry.new(name: "Imports", job_class_name: ProposalJob.name, pattern: "in/*.csv",
                                                archive_directory: "archive", properties: properties)
        job        = RocketJob::Jobs::UploadFileJob.new(job_class_name: ProposalJob.name, properties: properties)

        [[entry, "Dirmon entry \"Imports\" #{entry.id}"], [job, "UploadFileJob #{job.id} (queued)"]].each do |owner, where|
          proposals = owner.schema_proposals

          assert_equal [where], proposals.map(&:where)
          assert_match(/\AIts categories could not be read: NoMethodError: /, proposals.first.error)
        end
      end

      it "with the :hash mode are proposed" do
        entry = RocketJob::DirmonEntry.new(job_class_name: ProposalJob.name,
                                           properties:     {"input_categories" => [{"name" => "main", "mode" => "hash"}]})

        assert_equal [{"mode" => :line}], entry.schema_proposals.map(&:changes)
      end

      it "of a Dirmon entry or an UploadFileJob whose job class is not a Rocket Job propose nothing" do
        entry = RocketJob::DirmonEntry.new(job_class_name: "String", properties: properties)
        job   = RocketJob::Jobs::UploadFileJob.new(job_class_name: "String", properties: properties)

        assert_empty entry.schema_proposals
        assert_empty job.schema_proposals
      end

      it "without a deprecated option propose nothing" do
        entry = RocketJob::DirmonEntry.new(job_class_name: ProposalJob.name,
                                           properties:     {"input_categories" => [{"name" => "main", "format" => "csv"}]})

        assert_empty entry.schema_proposals
      end
    end

    describe "#apply" do
      # The :hash mode is changed to the Symbol :line, which is saved as a String.
      let(:properties) do
        {"input_categories" => [{"name" => "main", "format" => "csv", "allowed_columns" => %w[a], "mode" => "hash"}]}
      end

      let(:entry) do
        RocketJob::DirmonEntry.create!(name: "Imports", job_class_name: ProposalJob.name, pattern: "in/apply/*.csv",
                                       archive_directory: "/tmp/schema_proposal_archive", properties: properties)
      end

      let(:queued_job) do
        job = ProposalJob.new
        job.input_category.format          = :csv
        job.input_category.allowed_columns = %w[a b]
        job.save!
        RocketJob::Job.find(job.id)
      end

      it "sets the changes in the properties of a Dirmon entry, and saves it" do
        proposal = entry.schema_proposals.first

        before, after = proposal.apply

        assert_equal properties, before
        assert_equal entry.properties, after
        saved = RocketJob::DirmonEntry.find(entry.id).properties["input_categories"].first

        assert_equal "csv", saved["format"]
        assert_nil saved["allowed_columns"]
        assert_equal "line", saved["mode"]
        assert_equal [{"name" => "a"}], saved["schema"]["fields"]
        assert_empty RocketJob::DirmonEntry.find(entry.id).schema_proposals
        assert_equal saved["schema"], ProposalJob.from_properties(entry.properties).input_category.schema
      end

      it "shows the changes to a Dirmon entry without making them" do
        proposal = entry.schema_proposals.first

        before, after = proposal.apply(save: false)

        assert_equal properties, before
        assert_nil after["input_categories"].first["allowed_columns"]
        assert_equal properties, entry.properties
        assert_equal [before, after], proposal.apply(save: false)
        entry.update!(name: "Renamed")

        assert_equal properties, RocketJob::DirmonEntry.find(entry.id).properties
      end

      it "shows the paths in the properties of a Dirmon entry without their credentials" do
        entry.properties["input_categories"].first["file_name"] = "sftp://user:secret@example.org/in/people.csv"
        entry.save!

        before, after = RocketJob::DirmonEntry.find(entry.id).schema_proposals.first.apply(save: false)

        assert_equal "sftp://example.org/in/people.csv", before["input_categories"].first["file_name"]
        refute_includes after.inspect, "secret"
      end

      it "leaves the properties of a Dirmon entry as they were when it cannot be saved" do
        proposal = entry.schema_proposals.first

        RocketJob::DirmonEntry.stub_any_instance(:save!, ->(*) { raise(ArgumentError, "Not saved") }) do
          assert_raises(ArgumentError) { proposal.apply }
        end

        assert_equal properties, entry.properties
      end

      it "sets a deprecated option that the job class defines to its default, rather than removing it" do
        klass = Class.new(ProposalJob)
        klass.defined_input_categories = [RocketJob::Category::Input.new(format: :csv, skip_unknown: true)]
        proposal = RocketJob::SchemaProposal.new(where: "test", category: klass.defined_input_categories.first,
                                                 changes: {"skip_unknown" => false})

        properties = klass.properties_with_schema_proposal({"input_categories" => [{"name" => "main"}]}, proposal)

        assert_equal({"input_categories" => [{"name" => "main", "skip_unknown" => false}]}, properties)
      end

      it "raises for properties that no longer name the category" do
        proposal = entry.schema_proposals.first
        entry.properties = {"input_categories" => [{"name" => "other"}]}

        error = assert_raises(ArgumentError) { proposal.apply }

        assert_equal "#{proposal.where}: The properties no longer name this category", error.message
      end

      it "sets the changes in the properties of an UploadFileJob, and saves them while it is in the state it was read in" do
        upload   = RocketJob::Jobs::UploadFileJob.create!(job_class_name: ProposalJob.name, properties: properties,
                                                          upload_file_name: __FILE__)
        proposal = RocketJob::Job.find(upload.id).schema_proposals.first

        proposal.apply

        assert_nil RocketJob::Job.find(upload.id).properties["input_categories"].first["allowed_columns"]
        assert_nil proposal.owner.properties["input_categories"].first["allowed_columns"]
        refute_predicate proposal.owner, :changed?
      end

      it "is not applied to an UploadFileJob that is running, which has created its job already" do
        upload = RocketJob::Jobs::UploadFileJob.new(job_class_name: ProposalJob.name, properties: properties,
                                                    upload_file_name: __FILE__, state: :running)

        proposals = upload.schema_proposals

        assert_equal 1, proposals.size
        refute_predicate proposals.first, :applicable?
        assert_empty proposals.first.changes
        assert_equal ["It is creating its job from these properties as they are, so they are not changed. Let it " \
                      "finish, then check the job that it created."], proposals.first.notes
      end

      it "does not save the properties of an UploadFileJob that started meanwhile" do
        upload   = RocketJob::Jobs::UploadFileJob.create!(job_class_name: ProposalJob.name, properties: properties,
                                                          upload_file_name: __FILE__)
        proposal = RocketJob::Job.find(upload.id).schema_proposals.first
        RocketJob::Job.where(id: upload.id).update("$set" => {"state" => "running"})

        error = assert_raises(RuntimeError) { proposal.apply }

        assert_equal "#{proposal.where}: It is no longer queued, so it was not changed. Check it again.", error.message
        assert_equal properties, RocketJob::Job.find(upload.id).properties
        assert_equal properties, proposal.owner.properties
      end

      it "sets the changes in a category of a queued job, and saves it" do
        proposal = queued_job.schema_proposals.first

        before, after = proposal.apply

        assert_equal %w[a b], before["allowed_columns"]
        assert_nil after["allowed_columns"]
        category = RocketJob::Job.find(queued_job.id).input_category

        assert_nil category.allowed_columns
        assert_equal(%w[a b], category.schema["fields"].map { |field| field["name"] })
        assert_equal :csv, category.format
        assert_nil queued_job.input_category.allowed_columns
        refute_predicate queued_job, :changed?
      end

      it "shows the changes to a queued job without saving them" do
        proposal = queued_job.schema_proposals.first

        proposal.apply(save: false)

        assert_equal %w[a b], RocketJob::Job.find(queued_job.id).input_category.allowed_columns
        assert_equal %w[a b], queued_job.input_category.allowed_columns
      end

      it "does not save a queued job that a worker started meanwhile" do
        proposal = queued_job.schema_proposals.first
        RocketJob::Job.where(id: queued_job.id).update("$set" => {"state" => "running"})

        error = assert_raises(RuntimeError) { proposal.apply }

        assert_equal "#{proposal.where}: It is no longer queued, so it was not changed. Check it again.", error.message
        assert_equal %w[a b], RocketJob::Job.find(queued_job.id).input_category.allowed_columns
        assert_equal %w[a b], queued_job.input_category.allowed_columns
      end

      it "is identified by its owner" do
        assert_equal [entry.id], entry.schema_proposals.map(&:owner_id)
        assert_nil proposal(input(format: :csv, allowed_columns: %w[a])).owner_id
      end

      it "raises for a job class, whose code is changed instead" do
        proposal = proposal(input(format: :csv, allowed_columns: %w[a]))

        refute_predicate proposal, :applicable?
        error = assert_raises(ArgumentError) { proposal.apply }
        assert_equal "#{proposal.where}: Change the code of the job class", error.message
      end

      it "raises for a proposal with an error, or without changes" do
        with_error = RocketJob::SchemaProposal.new(where: "here", error: "Bad", changes: {"skip_unknown" => false})
        unchanged  = RocketJob::SchemaProposal.new(where: "here")
        [with_error, unchanged].each { |proposal| proposal.owner = entry }

        refute_predicate with_error, :applicable?
        refute_predicate unchanged, :applicable?
        assert_equal "here: Bad", assert_raises(ArgumentError) { with_error.apply }.message
        assert_equal "here: Nothing to apply", assert_raises(ArgumentError) { unchanged.apply }.message
      end

      it "raises, without changing its owner, for a category that would not be valid" do
        entry.properties = {"input_categories" => [{"name" => "main", "mode" => "hash", "slice_size" => nil}]}
        entry.save!(validate: false)
        proposal = RocketJob::DirmonEntry.find(entry.id).schema_proposals.first

        error = assert_raises(ArgumentError) { proposal.apply }

        assert_equal "#{proposal.where}: Slice size can't be blank", error.message
        assert_equal "hash", RocketJob::DirmonEntry.find(entry.id).properties["input_categories"].first["mode"]
      end
    end

    describe "an OnDemandBatchJob" do
      it "says when its code names a deprecated option" do
        job = RocketJob::Jobs::OnDemandBatchJob.new(code: "row", before_code: "upload(file, allowed_columns: %w[a])")

        assert_match(/Its before_code names a deprecated category or upload option/,
                     job.schema_proposals.last.notes.first)
      end

      it "says when its code names a deprecated mode" do
        ["upload(file, stream_mode: :line)", "input_category.mode = :hash", "upload(file, mode: :array)"].each do |code|
          job = RocketJob::Jobs::OnDemandBatchJob.new(code: "row", before_code: code)

          assert_match(/Its before_code names a deprecated/, job.schema_proposals.last&.notes&.first.to_s, code)
        end
      end

      it "says when its code names a deprecated mode as a String, or with a String or hash rocket key" do
        [
          %(input_category.mode = "hash"), %(input_category("mode" => "array")), %(input_category(:mode => :hash)),
          %(input_category('mode' => 'hash')), %(input_category(mode: "array")), %(input_category("mode": :hash))
        ].each do |code|
          job = RocketJob::Jobs::OnDemandBatchJob.new(code: "row", before_code: code)

          assert_match(/Its before_code names a deprecated/, job.schema_proposals.last&.notes&.first.to_s, code)
        end
      end

      it "says when its code passes a deprecated option of upload" do
        [
          "upload(file, on_first: ->(row) { row })", %(upload(file, delimiter: "|")), "upload(file, buffer_size: 1024)",
          %(upload(file, embedded_within: '"')), "upload(file, cleanse_header: false)",
          %(upload(file, "delimiter" => "|")), "upload(file, :on_first => nil)", %(job.upload file, "on_first": nil),
          "upload(\n  file_name,\n  on_first: ->(row) { row }\n)", %(upload("\#{dir}/a.csv", delimiter: "|")),
          "upload(file, columns: x.map { |c| c }, on_first: y)", %(upload(file, {delimiter: "|"}) { |row| row }),
          %(rows.each { |row| upload(row, stream_mode: :line) })
        ].each do |code|
          job = RocketJob::Jobs::OnDemandBatchJob.new(code: "row", before_code: code)

          assert_match(/Its before_code names a deprecated/, job.schema_proposals.last&.notes&.first.to_s, code)
        end
      end

      it "does not name a variable, or an option of another method, that has the name of a deprecated option of upload" do
        [
          "row.split(delimiter)", "size = buffer_size * 2", "on_first ? row : nil",
          %(upload { |io| IOStreams.path(file_name).each(:line, delimiter: "|") { |line| io << line } }),
          %(upload do |io| IOStreams.path(f).each(:line, delimiter: "|") { |l| io << l } end),
          %(upload(file); IOStreams.path(file_name).reader(buffer_size: 1024) { |io| io.read }),
          %(def split(row, delimiter: ",") = row), %(# upload, then split with delimiter: "|"),
          %(upload(IOStreams.path(file_name, delimiter: "|")))
        ].each do |code|
          job = RocketJob::Jobs::OnDemandBatchJob.new(code: code)

          assert_empty job.schema_proposals, code
        end
      end

      it "says when its code passes a deprecated option of upload in code that parses only as the body of perform" do
        job = RocketJob::Jobs::OnDemandBatchJob.new(code: "upload(file, delimiter: '|')\nrescue StandardError\n  raise")

        assert_match(/Its code names a deprecated/, job.schema_proposals.last&.notes&.first.to_s)
      end

      it "reads code that is nested too deeply to walk by recursion" do
        job = RocketJob::Jobs::OnDemandBatchJob.new(code: "#{Array.new(20_000, '1').join(' + ')}\nupload(file, on_first: nil)")

        assert_match(/Its code names a deprecated/, job.schema_proposals.last&.notes&.first.to_s)
      end

      it "says nothing about code that does not parse" do
        job = RocketJob::Jobs::OnDemandBatchJob.new(code: "row", before_code: "upload(file, :line, on_first")

        assert_empty job.schema_proposals
      end

      it "does not name validate_rows or the :line mode as deprecated" do
        job = RocketJob::Jobs::OnDemandBatchJob.new(code: "row", before_code: "upload(file, validate_rows: true)\nmode: :line")

        assert_empty job.schema_proposals
      end

      it "does not name a comparison with a mode, a ternary, nor another option that ends in mode, as deprecated" do
        [
          "input_category.mode == :hash", %(upload_mode = "hash"), %("mode" => "line"), "mode: :hashes",
          "selected = csv ? mode : :hash", %(selected = csv ? mode : "array")
        ].each do |code|
          job = RocketJob::Jobs::OnDemandBatchJob.new(code: "row", before_code: code)

          assert_empty job.schema_proposals, code
        end
      end
    end

    describe ".all" do
      it "lists a saved job whose class cannot be loaded, rather than stopping" do
        job = ProposalJob.new
        job.input_category.format       = :csv
        job.input_category.skip_unknown = true
        job.save!
        id = BSON::ObjectId.new
        RocketJob::Job.collection.insert_one("_id" => id, "_type" => "SchemaProposalTest::NoSuchJob", "state" => "queued")

        wheres = RocketJob::SchemaProposal.all.map(&:where)

        assert_includes wheres, "Job #{id}"
        assert_includes wheres, "SchemaProposalTest::ProposalJob #{job.id} (queued), input category main"
      ensure
        # Other tests load every saved job, which raises for this one.
        RocketJob::Job.collection.delete_many("_type" => "SchemaProposalTest::NoSuchJob")
      end

      it "lists a saved job that raises when it is read, rather than stopping or saying that its class cannot be loaded" do
        argument  = RaisingJob.create!(raises: "ArgumentError")
        no_method = RaisingJob.create!(raises: "NoMethodError")
        job       = ProposalJob.new
        job.input_category.format       = :csv
        job.input_category.skip_unknown = true
        job.save!

        proposals = RocketJob::SchemaProposal.all

        assert_equal "Its categories could not be read: ArgumentError: raised as it is read",
                     proposals.find { |proposal| proposal.where == "Job #{argument.id}" }.error
        no_method_proposal = proposals.find { |proposal| proposal.where == "Job #{no_method.id}" }

        assert_equal "Its categories could not be read: NoMethodError: raised as it is read", no_method_proposal.error
        assert_empty no_method_proposal.notes
        assert_includes proposals.map(&:where),
                        "SchemaProposalTest::ProposalJob #{job.id} (queued), input category main"
      ensure
        # Other tests load every saved job, which raises for these.
        RocketJob::Job.collection.delete_many("_type" => RaisingJob.name)
      end

      it "is answered by every loaded job class whose saved jobs propose schemas" do
        RocketJob::Job.descendants.each do |klass|
          next if klass.instance_method(:schema_proposals).owner == RocketJob::Plugins::Job::Model

          assert_predicate klass, :proposes_schemas?, klass.name
        end
      end

      it "does not read a saved job whose class proposes no schemas, such as a job without categories" do
        simple = SimpleJob.create!
        job    = ProposalJob.new
        job.input_category.format       = :csv
        job.input_category.skip_unknown = true
        job.save!
        read = []
        from_db = Mongoid::Factory.method(:from_db)
        reader  = lambda do |*args|
          read << args[1]["_id"]
          from_db.call(*args)
        end

        Mongoid::Factory.stub(:from_db, reader) do
          RocketJob::SchemaProposal.all
        end

        refute_predicate SimpleJob, :proposes_schemas?
        refute_includes read, simple.id
        assert_includes read, job.id
      end

      it "lists a Dirmon entry whose properties cannot be read, rather than stopping" do
        RocketJob::DirmonEntry.create!(
          name:              "Bad",
          job_class_name:    ProposalJob.name,
          pattern:           "test/files/schema_proposal/*.bad",
          archive_directory: "/tmp/schema_proposal_archive",
          properties:        {"input_categories" => [{"name" => "main", "bogus" => 1, "allowed_columns" => %w[a]}]}
        )

        proposal = RocketJob::SchemaProposal.all.find { |candidate| candidate.where.start_with?("Dirmon entry \"Bad\"") }

        assert_match(/Its categories could not be read: NoMethodError/, proposal.error)
      end
    end

    describe ".report" do
      it "says when there is nothing to change" do
        assert_equal "No deprecated category options were found.", RocketJob::SchemaProposal.report([])
      end

      it "shows each proposal and what to check in the files" do
        report = RocketJob::SchemaProposal.report([proposal(input(format: :csv, allowed_columns: %w[a]))])

        assert_includes report, "ProposalJob, input category main\n  Set: allowed_columns: remove\n  Set schema: "
        assert_includes report, "For every category moved to a schema, check its files"
      end

      it "lists the saved jobs and Dirmon entries" do
        job = ProposalJob.new
        job.input_category.format       = :csv
        job.input_category.skip_unknown = true
        job.save!
        RocketJob::DirmonEntry.create!(
          name:              "Imports",
          job_class_name:    ProposalJob.name,
          pattern:           "test/files/schema_proposal/*.csv",
          archive_directory: "/tmp/schema_proposal_archive",
          properties:        {"input_categories" => [{"name" => "main", "format" => "csv", "header_cleanser" => "none"}]}
        )

        wheres = RocketJob::SchemaProposal.all.map(&:where)

        assert_includes wheres, "SchemaProposalTest::ProposalJob #{job.id} (queued), input category main"
        assert(wheres.any? { |where| where.start_with?("Dirmon entry \"Imports\"") })
      end
    end
  end
end

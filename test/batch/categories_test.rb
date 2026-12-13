require_relative "../test_helper"

module Batch
  class CategoriesTest < Minitest::Test
    class CategoriesJob < RocketJob::Job
      include RocketJob::Batch

      def perform(record)
        record
      end
    end

    class ParentCategoriesJob < RocketJob::Job
      include RocketJob::Batch

      input_category slice_size: 10
      output_category format: :csv

      def perform(record)
        record
      end
    end

    # Adds categories, and redefines the main categories of its parent.
    class ChildCategoriesJob < ParentCategoriesJob
      input_category name: :other
      input_category slice_size: 5
      output_category name: :errors
      output_category format: :json
    end

    describe RocketJob::Batch::Categories do
      before do
        CategoriesJob.destroy_all
      end

      describe "#display_attributes" do
        it "shows the file name of each category without its credentials" do
          job = CategoriesJob.new
          job.input_category.file_name = "sftp://user:secret@sftp.example.org/in/file.csv"
          attrs = job.display_attributes

          assert_equal "sftp://sftp.example.org/in/file.csv", attrs["input_categories"].first["file_name"]
          assert_equal "sftp://user:secret@sftp.example.org/in/file.csv", job.input_category.file_name.to_s
        end
      end

      describe ".display_properties" do
        it "shows the file name of each category without its credentials" do
          properties = CategoriesJob.display_properties(
            "input_categories"  => [{"format" => "csv", "file_name" => "sftp://user:secret@sftp.example.org/in.csv"}],
            "output_categories" => [{"file_name" => "sftp://user:secret@sftp.example.org/out.csv"}]
          )

          assert_equal [{"format" => "csv", "file_name" => "sftp://sftp.example.org/in.csv"}], properties["input_categories"]
          assert_equal [{"file_name" => "sftp://sftp.example.org/out.csv"}], properties["output_categories"]
        end
      end

      after do
        CategoriesJob.destroy_all
      end

      # Builds a job from a raw (v5 era) persisted document, triggering the
      # after_initialize migration since the document is not a new record.
      def from_legacy(doc)
        doc = {"_id" => BSON::ObjectId.new}.merge(doc)
        Mongoid::Factory.from_db(CategoriesJob, doc)
      end

      describe ".input_category" do
        it "does not add the category of a subclass to its parent class" do
          assert_equal [:main], ParentCategoriesJob.defined_input_categories.collect(&:name)
          assert_equal %i[main other], ChildCategoriesJob.defined_input_categories.collect(&:name)
        end

        it "does not change the category of the parent class that a subclass redefines" do
          assert_equal 10, ParentCategoriesJob.defined_input_categories.first.slice_size
          assert_equal 5, ChildCategoriesJob.defined_input_categories.first.slice_size
        end

        it "builds the jobs of the parent class with its own input categories" do
          parent = ParentCategoriesJob.new.input_categories.collect { |category| [category.name, category.slice_size] }
          child  = ChildCategoriesJob.new.input_categories.collect { |category| [category.name, category.slice_size] }

          assert_equal [[:main, 10]], parent
          assert_equal [[:main, 5], [:other, 100]], child
        end

        it "gives a category that the parent class defines later only to the subclasses that define none" do
          parent = Class.new(CategoriesJob)
          parent.input_category(name: :first)
          child   = Class.new(parent)
          sibling = Class.new(parent)
          child.input_category(name: :child)
          parent.input_category(name: :late)

          assert_equal %i[first child], child.defined_input_categories.collect(&:name)
          assert_equal %i[first late], sibling.defined_input_categories.collect(&:name)
        end

        it "returns the category that it defines" do
          klass = Class.new(CategoriesJob)
          first = klass.input_category(name: :first)
          other = klass.input_category(name: :other)

          categories = klass.defined_input_categories

          assert_equal 2, categories.size
          assert_same first, categories.first
          assert_same other, categories.last
          assert_nil CategoriesJob.defined_input_categories
        end
      end

      describe ".output_category" do
        it "does not add the category of a subclass to its parent class" do
          assert_equal [:main], ParentCategoriesJob.defined_output_categories.collect(&:name)
          assert_equal %i[main errors], ChildCategoriesJob.defined_output_categories.collect(&:name)
        end

        it "does not change the category of the parent class that a subclass redefines" do
          assert_equal :csv, ParentCategoriesJob.defined_output_categories.first.format
          assert_equal :json, ChildCategoriesJob.defined_output_categories.first.format
        end

        it "builds the jobs of the parent class with its own output categories" do
          parent = ParentCategoriesJob.new.output_categories.collect { |category| [category.name, category.format] }
          child  = ChildCategoriesJob.new.output_categories.collect { |category| [category.name, category.format] }

          assert_equal [%i[main csv]], parent
          assert_equal [%i[main json], [:errors, nil]], child
        end

        it "returns the category that it defines" do
          klass = Class.new(CategoriesJob)
          first = klass.output_category(name: :first)
          other = klass.output_category(name: :other)

          categories = klass.defined_output_categories

          assert_equal 2, categories.size
          assert_same first, categories.first
          assert_same other, categories.last
          assert_nil CategoriesJob.defined_output_categories
        end
      end

      describe "#input_category?" do
        it "is true for a defined category" do
          assert CategoriesJob.new.input_category?(:main)
        end

        it "is false for an unknown category" do
          refute CategoriesJob.new.input_category?(:nope)
        end

        it "accepts a string name" do
          assert CategoriesJob.new.input_category?("main")
        end
      end

      describe "#output_category?" do
        it "is false when no output category is defined" do
          refute CategoriesJob.new.output_category?(:main)
        end
      end

      describe "#input_category" do
        it "returns a supplied Category::Input unchanged" do
          category = RocketJob::Category::Input.new(name: :main)

          assert_same category, CategoriesJob.new.input_category(category)
        end

        it "raises when supplied an output category" do
          category = RocketJob::Category::Output.new(name: :main)
          assert_raises(ArgumentError) { CategoriesJob.new.input_category(category) }
        end

        it "raises for an unknown category name" do
          error = assert_raises(ArgumentError) { CategoriesJob.new.input_category(:missing) }
          assert_includes error.message, "Unknown Input Category"
        end
      end

      describe "#output_category" do
        it "returns a supplied Category::Output unchanged" do
          category = RocketJob::Category::Output.new(name: :main)

          assert_same category, CategoriesJob.new.output_category(category)
        end

        it "raises when supplied an input category" do
          category = RocketJob::Category::Input.new(name: :main)
          assert_raises(ArgumentError) { CategoriesJob.new.output_category(category) }
        end
      end

      describe "#merge_input_categories" do
        it "does nothing when blank" do
          job = CategoriesJob.new
          job.merge_input_categories(nil)

          assert_equal 100, job.input_category.slice_size
        end

        it "merges properties into the matching category" do
          job = CategoriesJob.new
          job.merge_input_categories([{"name" => "main", "slice_size" => 25}])

          assert_equal 25, job.input_category(:main).slice_size
        end

        it "defaults the category name to main" do
          job = CategoriesJob.new
          job.merge_input_categories([{"slice_size" => 17}])

          assert_equal 17, job.input_category(:main).slice_size
        end
      end

      describe "#merge_output_categories" do
        it "does nothing when blank" do
          job = CategoriesJob.new

          assert_nil job.merge_output_categories([])
        end
      end

      describe ".from_properties" do
        it "builds a plain job when no categories are supplied" do
          job = CategoriesJob.from_properties("description" => "hello")

          assert_equal "hello", job.description
        end

        it "merges supplied input category properties onto the defaults" do
          job = CategoriesJob.from_properties(
            "description"      => "with categories",
            "input_categories" => [{"name" => "main", "slice_size" => 42}]
          )

          assert_equal "with categories", job.description
          assert_equal 42, job.input_category(:main).slice_size
        end
      end

      describe "#rocketjob_categories_migrate" do
        it "leaves modern documents untouched" do
          job = from_legacy("input_categories" => [{"name" => "main", "serializer" => "none"}])

          assert_equal :main, job.input_category.name
        end

        it "saves a change to a category of a job that was read from the database" do
          job = CategoriesJob.find(CategoriesJob.create!.id)
          job.input_category.slice_size = 50
          job.save!

          assert_equal 50, CategoriesJob.find(job.id).input_category.slice_size
        end

        it "migrates a compressed v5 job" do
          job = from_legacy(
            "input_categories" => [:main],
            "compress"         => true,
            "slice_size"       => 50
          )
          category = job.input_category(:main)

          assert_equal :compress, category.serializer
          assert_equal 50, category.slice_size
        end

        it "answers the categories that Rocket Job 5 saved, and as reading it converted them, without credentials" do
          job = from_legacy("input_categories" => [:main], "upload_file_name" => "sftp://user:secret@sftp.example.org/in.csv")

          before, after = job.converted_categories

          assert_equal({"input_categories" => [:main]}, before)
          assert_equal "main", after["input_categories"].first["name"]
          assert_equal "sftp://sftp.example.org/in.csv", after["input_categories"].first["file_name"]
          assert_equal "sftp://user:secret@sftp.example.org/in.csv", job.input_category.file_name.to_s
        end

        it "answers its categories as they are, when Rocket Job 5 did not save them" do
          before, after = CategoriesJob.new.converted_categories

          assert_equal after, before
          assert_equal "main", after["input_categories"].first["name"]
        end

        it "migrates an encrypted v5 job" do
          job      = from_legacy("input_categories" => [:main], "encrypt" => true)
          category = job.input_category(:main)

          assert_equal :encrypt, category.serializer
        end

        it "migrates tabular input attributes onto the main category" do
          job = from_legacy(
            "input_categories"     => [:main],
            "tabular_input_format" => :csv,
            "tabular_input_header" => %w[name value]
          )
          category = job.input_category(:main)

          assert_equal :csv, category.format
          assert_equal %w[name value], category.columns
        end

        it "migrates a non-main input category without tabular settings" do
          job = from_legacy(
            "input_categories"     => %i[main other],
            "tabular_input_format" => :csv
          )

          assert_equal :csv, job.input_category(:main).format
          assert_nil job.input_category(:other).format
        end

        it "builds an output category when collect_output was set" do
          job = from_legacy(
            "input_categories"      => [:main],
            "collect_output"        => true,
            "tabular_output_format" => :csv,
            "tabular_output_header" => %w[a b]
          )
          category = job.output_category(:main)

          assert_equal :csv, category.format
          assert_equal %w[a b], category.columns
        end

        it "does not build an output category when collect_output was false" do
          job = from_legacy("input_categories" => [:main], "collect_output" => false)

          assert_empty job.output_categories
        end

        it "migrates symbol output categories" do
          job = from_legacy(
            "input_categories"  => [:main],
            "output_categories" => %i[main extra],
            "collect_output"    => true
          )

          assert_equal %i[main extra], job.output_categories.collect(&:name)
        end
      end
    end
  end
end

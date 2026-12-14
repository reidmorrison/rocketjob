require_relative "test_helper"
require "tmpdir"

class ConfigTest < Minitest::Test
  class BatchJob < RocketJob::Job
    include RocketJob::Batch

    output_category

    def perform(record)
      record
    end
  end

  describe RocketJob::Config do
    describe ".load!" do
      after do
        # As test_helper.rb does.
        RocketJob::Config.load!("test", "test/config/mongoid.yml", "test/config/symmetric-encryption.yml")
        Mongoid.logger       = SemanticLogger[Mongoid]
        Mongo::Logger.logger = SemanticLogger[Mongo]
      end

      it "support multiple databases" do
        # Unlike test/config/mongoid.yml, whose clients share one database.
        databases = {
          "default"          => TEST_DATABASE,
          "rocketjob"        => "#{TEST_DATABASE}_jobs",
          "rocketjob_slices" => "#{TEST_DATABASE}_slices"
        }
        Dir.mktmpdir do |dir|
          clients = databases.transform_values { |database| {"uri" => "mongodb://127.0.0.1:27017/#{database}"} }
          File.write(File.join(dir, "mongoid.yml"), {"test" => {"clients" => clients}}.to_yaml)
          RocketJob::Config.load!("test", File.join(dir, "mongoid.yml"), File.join(dir, "symmetric-encryption.yml"))
        end
        job = BatchJob.new

        assert_equal "#{TEST_DATABASE}_jobs", job.collection.database.name
        assert_equal "#{TEST_DATABASE}_jobs", RocketJob::Server.collection.database.name
        assert_equal "#{TEST_DATABASE}_slices", job.input.all.collection.database.name
        assert_equal "#{TEST_DATABASE}_slices", job.output.all.collection.database.name
      end
    end

    describe ".filter" do
      let(:where_filter) { {"priority" => {"$lte" => 25}} }

      before do
        @filters = [RocketJob::Config.include_filter, RocketJob::Config.exclude_filter, RocketJob::Config.where_filter]
      end

      after do
        RocketJob::Config.include_filter, RocketJob::Config.exclude_filter, RocketJob::Config.where_filter = @filters
      end

      it "is nil without a filter" do
        RocketJob::Config.include_filter = nil
        RocketJob::Config.exclude_filter = nil
        RocketJob::Config.where_filter   = nil

        assert_nil RocketJob::Config.filter
      end

      it "combines the where_filter with the include_filter, without changing the where_filter" do
        RocketJob::Config.where_filter   = where_filter
        RocketJob::Config.include_filter = /DirmonJob/i

        assert_equal({"priority" => {"$lte" => 25}, "_type" => /DirmonJob/i}, RocketJob::Config.filter)
        assert_equal({"priority" => {"$lte" => 25}}, RocketJob::Config.where_filter)

        RocketJob::Config.include_filter = nil

        assert_equal({"priority" => {"$lte" => 25}}, RocketJob::Config.filter)
      end

      it "combines the where_filter with the exclude_filter, without changing the where_filter" do
        RocketJob::Config.where_filter   = where_filter
        RocketJob::Config.exclude_filter = /DirmonJob/i

        assert_equal({"priority" => {"$lte" => 25}, "_type" => {"$not" => /DirmonJob/i}}, RocketJob::Config.filter)
        assert_equal({"priority" => {"$lte" => 25}}, RocketJob::Config.where_filter)
      end

      it "combines a frozen where_filter with the include_filter" do
        RocketJob::Config.where_filter   = where_filter.freeze
        RocketJob::Config.include_filter = /DirmonJob/i

        assert_equal({"priority" => {"$lte" => 25}, "_type" => /DirmonJob/i}, RocketJob::Config.filter)
      end

      it "returns a copy of the where_filter, which a worker can add to" do
        RocketJob::Config.where_filter = where_filter

        RocketJob::Config.filter["state"] = "queued"

        assert_equal({"priority" => {"$lte" => 25}}, RocketJob::Config.where_filter)
      end

      it "raises when both an include_filter and an exclude_filter are supplied" do
        RocketJob::Config.include_filter = /DirmonJob/i
        RocketJob::Config.exclude_filter = /WeeklyReportJob/i

        assert_raises(ArgumentError) { RocketJob::Config.filter }
      end
    end
  end
end

require_relative "test_helper"

class ConfigTest < Minitest::Test
  describe RocketJob::Config do
    describe ".config" do
      it "support multiple databases" do
        assert_equal TEST_DATABASE, RocketJob::Job.collection.database.name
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

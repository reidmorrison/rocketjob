require_relative "test_helper"
require "json"

# The Grafana dashboard that `rails generate rocket_job:observability` writes queries the metrics by name, from the
# tables that the OpenTelemetry Collector writes to ClickHouse. RocketJob::Metrics owns those names, so the dashboard
# must ask for no metric and no dimension that Rocket Job does not record, and must show every metric that it does.
class ObservabilityDashboardTest < Minitest::Test
  DASHBOARD = File.expand_path(
    "../lib/generators/rocket_job/observability/templates/observability/grafana/dashboards/rocket_job.json",
    __dir__
  )

  describe "the Rocket Job dashboard" do
    let(:dashboard) { JSON.parse(File.read(DASHBOARD)) }

    let(:queries) do
      collect = lambda do |value|
        case value
        when Hash
          value.flat_map { |key, item| key == "rawSql" ? [item] : collect.call(item) }
        when Array
          value.flat_map { |item| collect.call(item) }
        else
          []
        end
      end
      collect.call(dashboard)
    end

    let(:metric_names) do
      RocketJob::Metrics.constants.
        map { |name| RocketJob::Metrics.const_get(name) }.
        grep(String).
        grep(/\A(messaging|rocket_job)\./)
    end

    it "queries every metric that Rocket Job records, and no other" do
      queried = queries.flat_map { |sql| sql.scan(/MetricName = '([^']+)'/).flatten }.uniq

      assert_equal metric_names.sort, queried.sort
    end

    it "reads only the dimensions that Rocket Job records" do
      dimensions = queries.flat_map { |sql| sql.scan(/(?<!Resource)Attributes\['([^']+)'\]/).flatten }.uniq

      assert_empty dimensions - RocketJob::Metrics::DIMENSION_KEYS
    end

    it "is listed with the dashboards of Semantic Logger, and lists them" do
      assert_includes dashboard["tags"], "semantic_logger"
      assert_equal ["semantic_logger"], dashboard["links"].first["tags"]
    end
  end
end

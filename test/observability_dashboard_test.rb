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
  # The keys that hold SQL: the query of each panel, and the query and its definition of each variable.
  SQL_KEYS = %w[rawSql query definition].freeze

  describe "the Rocket Job dashboard" do
    let(:dashboard) { JSON.parse(File.read(DASHBOARD)) }

    let(:queries) do
      collect = lambda do |value|
        case value
        when Hash
          value.flat_map { |key, item| SQL_KEYS.include?(key) ? [item] : collect.call(item) }
        when Array
          value.flat_map { |item| collect.call(item) }
        else
          []
        end
      end
      collect.call(dashboard)
    end

    # The links of each panel, and of its fields, such as each job class of a chart.
    let(:links) do
      collect = lambda do |value|
        case value
        when Hash
          value.flat_map { |key, item| key == "links" ? item : collect.call(item) }
        when Array
          value.flat_map { |item| collect.call(item) }
        else
          []
        end
      end
      collect.call(dashboard["panels"])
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

    it "reads only the metrics that Rocket Job records through its logger" do
      scopes  = queries.flat_map { |sql| sql.scan(/ScopeName = '([^']+)'/).flatten }.uniq
      systems = queries.flat_map { |sql| sql.scan(/Attributes\['messaging\.system\.name'\] = '([^']+)'/).flatten }.uniq

      assert_equal [RocketJob::Metrics.logger.name], scopes
      assert_equal [RocketJob::Metrics::SYSTEM], systems
    end

    # Rails Semantic Logger's Logs dashboard matches its `job` variable to the `job_class` named tag, which Rocket Job
    # puts on every entry logged while a job runs, see RocketJob::Job#rocket_job_log_tags, and its `logger` variable
    # only to the name of the logger of an entry.
    it "links each job class to the entries logged while its jobs run" do
      urls = links.map { |link| link["url"] }.grep(/__field\.labels\.job\b/)

      refute_empty urls
      urls.each do |url|
        assert_match(/&var-job=\$\{__field\.labels\.job:percentencode\}(&|\z)/, url)
        refute_match(/var-logger=/, url)
      end
    end

    it "is listed with the dashboards of Semantic Logger, and lists them" do
      assert_includes dashboard["tags"], "semantic_logger"
      assert_equal ["semantic_logger"], dashboard["links"].first["tags"]
    end
  end
end

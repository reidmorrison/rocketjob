require "rails/generators"

module RocketJob
  module Generators
    # Adds the Rocket Job dashboard to the local observability stack of Rails Semantic Logger, for development:
    #
    #   bin/rails generate rails_semantic_logger:observability
    #   bin/rails generate rocket_job:observability
    #
    # Rails Semantic Logger's generator writes the stack: the OpenTelemetry Collector, ClickHouse, and Grafana,
    # which loads every dashboard in observability/grafana/dashboards. This one writes Rocket Job's dashboard
    # there, beside the Rails ones, since Rocket Job names its own metrics (see RocketJob::Metrics). The dashboard
    # reads the stack's ClickHouse data source and links to its Logs dashboard.
    class ObservabilityGenerator < ::Rails::Generators::Base
      DASHBOARD = "observability/grafana/dashboards/rocket_job.json".freeze

      source_root File.expand_path("templates", __dir__)

      desc "Add the Rocket Job dashboard to the observability stack of `rails generate rails_semantic_logger:observability`."

      def create_dashboard
        unless behavior == :revoke || File.directory?(File.join(destination_root, File.dirname(DASHBOARD)))
          say_status :warn, "#{File.dirname(DASHBOARD)} is missing: run `bin/rails generate " \
                            "rails_semantic_logger:observability` first, which writes the stack", :yellow
        end
        copy_file DASHBOARD
      end

      def show_next_steps
        return if behavior == :revoke || options[:pretend]

        say <<~TEXT

          Grafana loads the Rocket Job dashboard when it starts. To show the jobs in each state, and the slices that
          the running batch jobs have left, turn on the job counts, which read MongoDB, in development:

            config.rocket_job.report_job_counts = true
        TEXT
      end
    end
  end
end

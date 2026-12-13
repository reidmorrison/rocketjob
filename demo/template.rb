# Rails application template that builds the Rocket Job demo app (demo/Dockerfile runs it):
#
#   rails new rocketjob_demo --minimal --skip-active-record -m demo/template.rb
#
# It adds Rocket Job from this checkout, and Rails Semantic Logger from rubygems.org, runs Rails Semantic Logger's
# observability generator and Rocket Job's, just as a user would, then adds the demo's jobs and the task that
# creates them. The dashboards that the demo shows are then those that the generators write.

gem "rails_semantic_logger", "~> 6.0.0.beta1"
gem "mongoid", "~> 9.1"
gem "rocketjob", path: File.expand_path("..", __dir__)

# Rocket Job's jobs and slices are in MongoDB, in the compose file's mongodb service.
def add_mongoid_config
  file "config/mongoid.yml", <<~YAML
    development:
      clients:
        default: &default
          uri: <%= ENV.fetch("MONGODB_URI", "mongodb://mongodb:27017/rocketjob_demo") %>
          options:
            server_selection_timeout: 10
        rocketjob:
          <<: *default
        rocketjob_slices:
          <<: *default
      options:
        use_utc: true
  YAML
end

def add_rocket_job_config
  environment(<<~RUBY, env: "development")
    # Report the jobs in each state, how long the oldest queued job has waited, and the slices that the running
    # batch jobs have left, for the Rocket Job dashboard. Each report reads MongoDB.
    config.rocket_job.report_job_counts = true

    # The MongoDB driver logs each command at debug, several for each job and slice. Metrics are recorded at
    # every level.
    config.log_level = :info
  RUBY
end

# The demo's jobs, and the demo:traffic and demo:burst tasks that create them.
def add_demo_files
  root = File.expand_path("files", __dir__)
  Dir.glob("**/*", base: root).each do |path|
    copy_file File.join(root, path), path unless File.directory?(File.join(root, path))
  end
end

after_bundle do
  generate "rails_semantic_logger:observability"
  generate "rocket_job:observability"
  add_mongoid_config
  add_rocket_job_config
  add_demo_files
end

namespace :rocket_job do
  namespace :upgrade do
    # Loads every job class, so that the categories of each are checked, see RocketJob::SchemaProposal.all, also where
    # Rails does not load them all, such as in development: those of the application and its engines, and those of gems
    # with a Zeitwerk loader of their own, which Rails.application.eager_load! leaves out.
    desc "Load every job class, for the other rocket_job:upgrade tasks"
    task load_classes: :environment do
      Rails.application.eager_load!
      Zeitwerk::Loader.eager_load_all if defined?(Zeitwerk::Loader)
    end

    desc "List what to change in the database before upgrading to Rocket Job 8"
    task check: :load_classes do
      puts RocketJob::Upgrade.report
    end

    desc "Show the changes that rocket_job:upgrade:check lists which need no change of code, and make them with " \
         "CONFIRM=true, or only those of the Dirmon entries or jobs with ONLY=<id>,<id>"
    task apply: :load_classes do
      puts RocketJob::Upgrade.apply(confirm: ENV["CONFIRM"] == "true", only: ENV["ONLY"].presence)
    end
  end
end

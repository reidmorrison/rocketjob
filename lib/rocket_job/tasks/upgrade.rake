namespace :rocket_job do
  namespace :upgrade do
    desc "List what to change in the database before upgrading to Rocket Job 8"
    task check: :environment do
      # Every job class, so that the categories of each are checked, see RocketJob::SchemaProposal.all.
      Rails.application.eager_load!
      puts RocketJob::Upgrade.report
    end
  end
end

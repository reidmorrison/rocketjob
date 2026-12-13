module RocketJob
  # What to change in the database before upgrading to Rocket Job 8, which cannot use some of what Rocket Job 7 saved,
  # see .findings: the category options that Rocket Job 8 removes, whose replacing schema RocketJob::SchemaProposal
  # proposes, and the saved jobs that Rocket Job 8 cannot read, or runs differently.
  #
  # The deprecation warnings name the code to change, see RocketJob::Deprecation. This finds what the database holds,
  # which reading it back does not warn about. It changes nothing.
  #
  # Run it with `bin/rails rocket_job:upgrade:check`, which loads the job classes first, or from a console of the
  # application once its job classes are loaded, for example in Rails with `Rails.application.eager_load!` and
  # `Zeitwerk::Loader.eager_load_all`, which also loads those of gems with a Zeitwerk loader of their own:
  #   puts RocketJob::Upgrade.report
  module Upgrade
    autoload :Finding, "rocket_job/upgrade/finding"

    # The states of a saved job that Plugins::Singleton counts as active in Rocket Job 8, which adds paused.
    SINGLETON_ACTIVE_STATES = %w[running queued paused].freeze

    # What .report says when nothing was found.
    NOTHING_FOUND = "Nothing was found to change before upgrading to Rocket Job 8.".freeze

    # Returns [Array<RocketJob::SchemaProposal|RocketJob::Upgrade::Finding>] what to change before upgrading to Rocket
    # Job 8: the schema proposed for each category option that it removes, see RocketJob::SchemaProposal.all, the batch
    # jobs saved by Rocket Job 5, see .v5_jobs, the paused jobs that would resume to running, see .paused_jobs, and
    # the classes of Singleton jobs with more than one active job, see .singleton_jobs.
    def self.findings
      [*RocketJob::SchemaProposal.all, *v5_jobs, *paused_jobs, *singleton_jobs]
    end

    # Returns [String] the findings, see .findings, to print, or NOTHING_FOUND when there are none.
    def self.report(findings = self.findings)
      return NOTHING_FOUND if findings.empty?

      proposals, others = findings.partition { |finding| finding.is_a?(RocketJob::SchemaProposal) }
      sections = others.map(&:to_s)
      sections << RocketJob::SchemaProposal.report(proposals) unless proposals.empty?
      sections.join("\n\n")
    end

    # Returns [Array<RocketJob::Upgrade::Finding>] the batch jobs, in any state, whose categories Rocket Job 5 saved,
    # see RocketJob::Batch::Categories::SAVED_BY_V5. Rocket Job 7 converts them when such a job is read, and saves them
    # when it is saved, but Rocket Job 8 cannot read them.
    def self.v5_jobs
      projection = {"_type" => 1, "state" => 1}
      documents  = RocketJob::Job.collection.find(RocketJob::Batch::Categories::SAVED_BY_V5, projection: projection)
      documents.map do |document|
        Finding.new(
          where: "#{document['_type'] || RocketJob::Job.name} #{document['_id']} (#{document['state']})",
          notes: ["Its categories were saved by Rocket Job 5, which Rocket Job 8 cannot read. Destroy it, or save " \
                  "it with Rocket Job 7, which saves them as Rocket Job 8 reads them."]
        )
      end
    end

    # Returns [Array<RocketJob::Upgrade::Finding>] the paused jobs that hold a `started_at`, but cannot be paused while
    # they run, see RocketJob::Plugins::Job::StateMachine#pausable_while_running?, so they were paused while queued,
    # after an earlier run, such as a job that failed and was retried. Each resumes to running, where no worker runs it.
    # A job whose class cannot be loaded is left out: RocketJob::SchemaProposal.all names it.
    def self.paused_jobs
      RocketJob::Job.collection.find("state" => "paused", "started_at" => {"$ne" => nil}).filter_map do |document|
        job = Mongoid::Factory.from_db(RocketJob::Job, document)
        next if job.pausable_while_running?

        Finding.new(
          where: "#{job.class.name} #{job.id} (paused)",
          notes: ["It was paused while queued, after it ran before, such as a job that failed and was retried, and " \
                  "still holds the start of that run, so it resumes to running, where no worker runs it. Unset its " \
                  "started_at, so that it resumes to queued."]
        )
      rescue Mongoid::Errors::UnknownModel
        nil
      rescue StandardError => e
        Finding.new(
          where: "Job #{document['_id']} (paused)",
          notes: ["It could not be read, so whether it resumes to running cannot be told: #{e.class}: #{e.message}"]
        )
      end
    end

    # Returns [Array<RocketJob::Upgrade::Finding>] each class of Singleton jobs, see RocketJob::Plugins::Singleton,
    # that has a job that is running, queued or paused, while another of the jobs that its validation counts, those of
    # the class and of its subclasses, see RocketJob::Plugins::Singleton.rocket_job_singleton_jobs, is too. Rocket Job 8
    # also counts a paused job as active, so such a job fails validation when it is saved, such as when a server starts
    # it. Only the classes that are loaded are checked.
    def self.singleton_jobs
      classes = RocketJob::Job.descendants.select { |klass| klass.name && klass.include?(RocketJob::Plugins::Singleton) }
      classes.sort_by(&:name).filter_map do |klass|
        jobs = klass.rocket_job_singleton_jobs(SINGLETON_ACTIVE_STATES).pluck(:_id, :_type, :state)
        next if jobs.size < 2 || jobs.none? { |_id, type, _state| type == klass.discriminator_value }

        listed = jobs.map do |id, type, state|
          type == klass.discriminator_value ? "#{id} (#{state})" : "#{id} (#{state}, #{type})"
        end
        Finding.new(
          where: "#{klass.name}: #{listed.join(', ')}",
          notes: ["Rocket Job 8 counts a paused job as active, so while more than one of these is running, queued " \
                  "or paused, each of this class fails validation when it is saved, such as when a server starts it. " \
                  "Abort or destroy all but one of them."]
        )
      end
    end
  end
end

module RocketJob
  module Jobs
    # Applies Retention policies to how long jobs are kept.
    #
    # Retentions are specific to each state so that for example completed
    # jobs can be cleaned up before jobs that are running.
    #
    # Another instance with the same cron_schedule cannot be created while one with it is queued, running, failed or
    # paused, see RocketJob::Plugins::Cron. One with another cron_schedule can, and since the next run is created when
    # this one starts, a run that takes longer than its schedule overlaps the next one.
    #
    # Example:
    #   RocketJob::Jobs::HousekeepingJob.create!
    #
    # Example, with the default values that can be modified:
    #   RocketJob::Jobs::HousekeepingJob.create!(
    #     aborted_retention:   7.days,
    #     completed_retention: 7.days,
    #     failed_retention:    14.days,
    #     paused_retention:    nil,
    #     queued_retention:    nil
    #   )
    #
    # Example, overriding defaults and disabling removal of failed jobs:
    #   RocketJob::Jobs::HousekeepingJob.create!(
    #     aborted_retention:   1.day,
    #     completed_retention: 30.minutes,
    #     failed_retention:    nil
    #   )
    class HousekeepingJob < RocketJob::Job
      include RocketJob::Plugins::Cron

      # Runs every 15 minutes on the 15 minute period
      self.cron_schedule = "0,15,30,45 * * * * UTC"
      self.description   = "Cleans out historical jobs, and zombie servers."
      self.priority      = 25

      # Whether to destroy zombie servers automatically
      field :destroy_zombies, type: Mongoid::Boolean, default: true, user_editable: true, copy_on_restart: true

      # Retention intervals in seconds.
      # Set to nil to retain everything.
      field :aborted_retention, type: Integer, default: 7.days, user_editable: true, copy_on_restart: true
      field :completed_retention, type: Integer, default: 7.days, user_editable: true, copy_on_restart: true
      field :failed_retention, type: Integer, default: 14.days, user_editable: true, copy_on_restart: true
      field :paused_retention, type: Integer, user_editable: true, copy_on_restart: true
      field :queued_retention, type: Integer, user_editable: true, copy_on_restart: true

      def perform
        destroy_jobs(RocketJob::Job.aborted.where(completed_at: {"$lte" => aborted_retention.seconds.ago})) if aborted_retention
        if completed_retention
          destroy_jobs(RocketJob::Job.completed.where(completed_at: {"$lte" => completed_retention.seconds.ago}))
        end
        destroy_jobs(RocketJob::Job.failed.where(completed_at: {"$lte" => failed_retention.seconds.ago})) if failed_retention
        destroy_jobs(RocketJob::Job.paused.where(completed_at: {"$lte" => paused_retention.seconds.ago})) if paused_retention
        destroy_jobs(overdue_queued_jobs(queued_retention.seconds.ago)) if queued_retention
      ensure
        # Also when a retention fails, since this is the only automatic recovery of the jobs of a server that died. After
        # the retentions, since a job that it requeues keeps its created_at and run_at, so that the queued_retention
        # would otherwise destroy it before a worker could start it.
        if destroy_zombies
          # Cleanup zombie servers
          RocketJob::Server.destroy_zombies
          # Requeue jobs where the worker is in the zombie state and its server has gone away
          RocketJob::ActiveWorker.requeue_zombies
        end
      end

      private

      # Returns [Mongoid::Criteria] the queued jobs that have been due to run since before the supplied time: created
      # then, without a time to run, or with a time to run before then. Not a scheduled job that is not due yet, such as
      # the next run of a monthly cron job, or a job that waits to be retried, however long ago it was created.
      def overdue_queued_jobs(time)
        RocketJob::Job.queued.any_of({run_at: nil, created_at: {"$lte" => time}}, {run_at: {"$lte" => time}})
      end

      # Destroys each job that the supplied query finds, with its slices, see RocketJob::Batch::StateMachine#cleanup!.
      #
      # A job whose class this process does not load is skipped, and logged, see RocketJob::Job.each_loadable, rather
      # than ending the destruction of every job after it: it is kept, since its slices cannot be found without its class.
      def destroy_jobs(query)
        query.each_loadable(&:destroy)
      end
    end
  end
end

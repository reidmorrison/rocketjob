# Rolls up the imported rows every minute, as a scheduled (cron) job, but not while an import runs: the
# ThrottleDependentJobs plugin holds it back until they have finished.
class RollupJob < RocketJob::Job
  include RocketJob::Plugins::Cron
  include RocketJob::Plugins::ThrottleDependentJobs

  self.cron_schedule = "* * * * * UTC"
  self.priority      = 70

  depends_on_job "ImportJob"

  def perform
    sleep(rand(1.0..2.0))
    logger.info("Rolled up imports")
  end
end

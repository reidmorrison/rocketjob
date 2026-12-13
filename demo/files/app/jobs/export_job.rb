# Exports to a partner whose system takes only one export at a time, so only one runs at once: the others wait
# in the queue, and each worker that finds them throttled counts it.
class ExportJob < RocketJob::Job
  self.priority              = 60
  self.throttle_running_jobs = 1

  field :partner, type: String

  def perform
    sleep(rand(2.0..4.0))
    logger.info("Exported", partner: partner)
  end
end

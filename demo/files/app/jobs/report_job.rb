# Builds a report. One attempt in eight finds the report store unavailable, and the Retry plugin retries it a few
# seconds later. Every twentieth report has no rows, and fails each retry, so it stays failed until housekeeping
# removes it.
class ReportJob < RocketJob::Job
  include RocketJob::Plugins::Retry

  class ReportStoreUnavailable < StandardError; end
  class EmptyReport < StandardError; end

  self.priority    = 40
  self.retry_limit = 2

  field :report_id, type: Integer

  def perform
    logger.measure_info("Built report", payload: {report_id: report_id}) do
      sleep(rand(0.1..0.6))
      raise(EmptyReport, "Report #{report_id} has no rows") if (report_id % 20).zero?
      raise(ReportStoreUnavailable, "Report store unavailable") if rand < 0.125
    end
  end
end

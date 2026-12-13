# Imports a file of rows: a batch job, whose rows are uploaded into slices of 100 that the workers of every server
# process at once, at most 6 at a time. A row marked "bad" raises, which fails its slice. Once only failed slices
# are left, the job fails, until housekeeping removes it.
class ImportJob < RocketJob::Job
  include RocketJob::Batch

  class BadRow < StandardError; end

  self.priority                 = 50
  self.throttle_running_workers = 6

  input_category slice_size: 100

  field :file_name, type: String

  before_batch :download_reference_data
  after_batch :publish_totals

  def perform(row)
    sleep(rand(0.001..0.004))
    raise(BadRow, "Row has no account number: #{row}") if row.end_with?("bad")

    row
  end

  private

  def download_reference_data
    sleep(rand(0.3..1.0))
    logger.info("Downloaded reference data", file_name: file_name)
  end

  def publish_totals
    sleep(rand(0.1..0.4))
    logger.info("Published totals", file_name: file_name, record_count: record_count)
  end
end

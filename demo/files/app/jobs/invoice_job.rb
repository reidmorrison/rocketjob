# Sends an invoice: many small, quick jobs, at a higher priority than the others.
class InvoiceJob < RocketJob::Job
  self.priority = 30

  field :invoice_id, type: Integer

  def perform
    sleep(rand(0.01..0.08))
    logger.info("Sent invoice", invoice_id: invoice_id)
  end
end

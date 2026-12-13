# Creates jobs as an application would, for the Rocket Job servers of the demo to run: a steady mix, or a burst.
class DemoTraffic
  # The simple jobs of the steady mix, each with its share of the jobs created.
  MIX = [
    [55, -> { InvoiceJob.create!(invoice_id: rand(1..100_000)) }],
    [25, -> { ReportJob.create!(report_id: rand(1..1_000)) }],
    # Scheduled to run later, so that some jobs are queued but not ready yet.
    [12, -> { ReportJob.create!(report_id: rand(1..1_000), run_at: Time.now + rand(15..90)) }],
    [8, -> { ExportJob.create!(partner: %w[acme globex initech].sample) }]
  ].freeze

  PARTNERS = %w[acme globex initech].freeze

  # Seconds between the imports of the steady mix.
  IMPORT_EVERY = 30..50

  # Creates the scheduled jobs, which run every minute: the rollup, and housekeeping, which removes the jobs that
  # failed or were aborted more than 5 minutes ago. Each is a singleton, so another start creates none.
  def schedule
    RollupJob.create
    RocketJob::Jobs::HousekeepingJob.create(
      cron_schedule:       "* * * * * UTC",
      aborted_retention:   5.minutes,
      completed_retention: 5.minutes,
      failed_retention:    5.minutes
    )
  end

  # A steady mix of jobs, for `seconds`, or until stopped when it is 0.
  def steady(seconds:)
    schedule
    deadline    = seconds.zero? ? nil : Time.now + seconds
    next_import = Time.now
    until deadline && Time.now > deadline
      if Time.now >= next_import
        import(rows: rand(2_000..8_000))
        next_import = Time.now + rand(IMPORT_EVERY)
      end
      pick.call
      sleep(rand(0.1..0.5))
    end
  end

  # A burst of jobs, more than the workers keep up with for a while, so that the queue grows and drains.
  def burst
    400.times { InvoiceJob.create!(invoice_id: rand(1..100_000)) }
    40.times { ReportJob.create!(report_id: rand(1..1_000)) }
    10.times { ExportJob.create!(partner: PARTNERS.sample) }
    3.times { import(rows: 20_000) }
  end

  private

  # Creates an import of `rows` rows. One import in four has a bad row, which fails its slice, and so the job.
  def import(rows:)
    bad_row = rand(rows) if rand < 0.25
    job     = ImportJob.new(file_name: "accounts-#{Time.now.strftime('%H%M%S')}.csv")
    job.upload do |records|
      rows.times { |row| records << (row == bad_row ? "row #{row} bad" : "row #{row}") }
    end
    job.save!
  end

  def pick
    roll = rand(100)
    MIX.each do |share, create|
      return create if roll < share

      roll -= share
    end
  end
end

namespace :demo do
  desc "Create a steady mix of jobs for the Rocket Job servers (DURATION=0 runs until stopped)"
  task traffic: :environment do
    DemoTraffic.new.steady(seconds: Integer(ENV.fetch("DURATION", "0")))
  end

  desc "Create a burst of jobs, more than the workers keep up with for a while"
  task burst: :environment do
    DemoTraffic.new.burst
  end
end

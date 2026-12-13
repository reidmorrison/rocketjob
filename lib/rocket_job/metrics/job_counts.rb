module RocketJob
  module Metrics
    # Reports, once in each interval, the jobs in each state, as gauges, see Gauges:
    #
    # * `rocket_job.job.count`: the jobs of each class (`rocket_job.job.class`) in each state
    #   (`rocket_job.job.state`): `queued` (ready to run now), `scheduled` (queued to run later), `running`,
    #   `paused`, `failed`, `aborted`, and `completed` (the jobs kept once they completed, see destroy_on_complete).
    # * `rocket_job.queue.latency`: how long, in seconds, the job of each class that has been ready to run the
    #   longest has waited for a worker, see Plugins::Job::Model#rocket_job_ready_at.
    #
    # They read MongoDB, with one aggregation over every job, so they are reported only while
    # Config.report_job_counts is true. Rocket Job has no process that supervises the others, so each server reads
    # them: every server reads the same jobs, so take the highest reading of a gauge across the servers, never their
    # sum.
    class JobCounts < Gauges
      private

      def read(now: Time.now)
        RocketJob::Job.state_counts(now).each_with_object({}) do |row, readings|
          dimensions = Metrics.job_dimensions(row[:job_class])
          readings[[JOB_COUNT, "{job}", dimensions.merge("rocket_job.job.state" => row[:state].to_s)]] = row[:count]
          next unless row[:state] == :queued && row[:ready_at]

          readings[[QUEUE_LATENCY, "s", dimensions]] = [now - row[:ready_at], 0].max.to_f
        end
      end
    end
  end
end

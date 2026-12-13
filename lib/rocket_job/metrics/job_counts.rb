module RocketJob
  module Metrics
    # Reports, once in each interval, the jobs in each state and the slices that the running batch jobs have left,
    # as gauges:
    #
    # * `rocket_job.job.count`: the jobs of each class (`rocket_job.job.class`) in each state
    #   (`rocket_job.job.state`): `queued` (ready to run now), `scheduled` (queued to run later), `running`,
    #   `paused`, `failed`, `aborted`, and `completed` (the jobs kept once they completed, see destroy_on_complete).
    # * `rocket_job.queue.latency`: how long, in seconds, the job of each class that has been ready to run the
    #   longest has waited for a worker, see Plugins::Job::Model#ready_at.
    # * `rocket_job.slice.count`: the slices that the running batch jobs of each class have left in their main
    #   input, by `rocket_job.slice.state`: `queued`, `running` and `failed`.
    #
    # A series that had a value at the previous reading, but has none now, reports 0 once, rather than nothing, so
    # that a chart shows it drop to 0 rather than end at its last value.
    #
    # They read MongoDB: one aggregation over every job, and one over the input slices of each running batch job, so
    # they are reported only while Config.report_job_counts is true. Rocket Job has no process that supervises the
    # others, so each server reads them: every server reads the same jobs, so take the highest reading of a gauge
    # across the servers, never their sum.
    class JobCounts
      SLICE_STATES = %w[queued running failed].freeze

      def initialize
        @previous = {}
      end

      # Reports the current counts to `metrics`, as Semantic Logger's observe_metrics yields it.
      def report(metrics, now: Time.now)
        readings = jobs(now).merge(slices)
        @previous.each_key { |series| readings[series] ||= 0 }
        readings.each do |(name, unit, dimensions), value|
          metrics.gauge(name, value, unit: unit, dimensions: dimensions)
        end
        @previous = readings.reject { |_series, value| value.zero? }
      end

      private

      # Returns [Hash<Array(String, String, Hash), Numeric>] the value of each series of the job counts and the queue
      # latency, by its name, unit and dimensions.
      def jobs(now)
        RocketJob::Job.state_counts(now).each_with_object({}) do |row, readings|
          dimensions = Metrics.job_dimensions(row[:job_class])
          readings[[JOB_COUNT, "{job}", dimensions.merge("rocket_job.job.state" => row[:state].to_s)]] = row[:count]
          next unless row[:state] == :queued && row[:ready_at]

          readings[[QUEUE_LATENCY, "s", dimensions]] = [now - row[:ready_at], 0].max.to_f
        end
      end

      # Returns [Hash<Array(String, String, Hash), Integer>] the slices left by job class and state, summed over the
      # running batch jobs of each class. Only a batch job has a sub state.
      def slices
        readings = Hash.new(0)
        RocketJob::Job.running.where(:sub_state.exists => true).each do |job|
          dimensions = Metrics.job_dimensions(job.class)
          job.input.state_counts.slice(*SLICE_STATES).each do |state, count|
            readings[[SLICE_COUNT, "{slice}", dimensions.merge("rocket_job.slice.state" => state)]] += count
          end
        end
        readings
      end
    end
  end
end

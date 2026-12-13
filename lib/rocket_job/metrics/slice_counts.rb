module RocketJob
  module Metrics
    # Reports, once in each interval, the slices that the running batch jobs of each class have left in their main
    # input, see Batch::Model#slices_left, summed over the jobs of each class, as the gauge `rocket_job.slice.count`,
    # by `rocket_job.slice.state`, see Gauges.
    #
    # They read MongoDB, the running batch jobs and the slices of each, so they are reported only while
    # Config.report_job_counts is true. A running batch job whose class this process does not have, such as one that
    # servers of another application run, is left out. Every server reads the same slices, so take the highest
    # reading across the servers, never their sum.
    class SliceCounts < Gauges
      private

      def read
        readings = Hash.new(0)
        # One at a time, since a job of a class that cannot be loaded would end the reading of every job after it.
        RocketJob::Batch.running_jobs.pluck(:id).each do |id|
          job = running_job(id)
          next unless job

          dimensions = Metrics.job_dimensions(job.rocket_job_class_name)
          job.slices_left.each do |state, count|
            readings[[SLICE_COUNT, "{slice}", dimensions.merge("rocket_job.slice.state" => state)]] += count
          end
        end
        readings
      end

      # Returns [RocketJob::Job] the running batch job, or nil once it no longer runs, or when this process does not have
      # its class, or has a class of that name that is not a batch job.
      def running_job(id)
        job = RocketJob::Batch.running_jobs.where(id: id).first
        job if job.is_a?(RocketJob::Batch)
      rescue Mongoid::Errors::UnknownModel
        nil
      end
    end
  end
end

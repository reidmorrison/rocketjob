require "active_support/concern"
require "fugit"

module RocketJob
  module Plugins
    # Ensure that a job will only run between certain hours of the day, regardless of when it was
    # created/enqueued. Useful for creating a job now that should only be processed later during a
    # specific time window. If the time window is already active the job is able to be processed
    # immediately.
    #
    # Example: Process this job on Monday's between 8am and 10am.
    #
    # Example: Run this job on the 1st of every month from midnight for the entire day.
    #
    # Since the cron schedule supports time zones it is easy to setup jobs to run at UTC or any other time zone.
    #
    # Example:
    # # Only run the job between the hours of 8:30am and 8:30pm. If it is after 8:30pm schedule
    # # it to run at 8:30am the next day.
    # class BusinessHoursJob < RocketJob::Job
    #   include RocketJob::Plugins::ProcessingWindow
    #
    #   # The start of the processing window
    #   self.processing_schedule = "30 8 * * * America/New_York"
    #
    #   # How long the processing window is:
    #   self.processing_duration = 12.hours
    #
    #   def perform
    #     # Job will only run between 8:30am and 8:30pm Eastern
    #   end
    # end
    #
    # Note:
    #   If a job is created/enqueued during the processing window, but due to busy/unavailable workers
    #   is not processed during the window, the current job will be re-queued for the beginning
    #   of the next processing window.
    module ProcessingWindow
      extend ActiveSupport::Concern

      included do
        field :processing_schedule, type: String, class_attribute: true, user_editable: true, copy_on_restart: true
        field :processing_duration, type: Integer, class_attribute: true, user_editable: true, copy_on_restart: true

        before_create :rocket_job_processing_window_set_run_at
        before_retry :rocket_job_processing_window_set_run_at
        after_start :rocket_job_processing_window_check

        validates_presence_of :processing_schedule, :processing_duration
        validates_each :processing_schedule do |record, attr, value|
          record.errors.add(attr, "Invalid schedule: #{value.inspect}") unless Fugit::Cron.new(value)
        end
      end

      # Returns [true|false] whether this job is inside its processing window at the supplied time, by default now.
      def rocket_job_processing_window_active?(time = Time.now.utc)
        # Fugit's previous_time is before the second that it is given, so it is given the next second: otherwise the
        # first second of the window would be outside it, and a job would wait for the next window.
        previous_time = Fugit::Cron.new(processing_schedule).previous_time(time + 1).to_utc_time
        # Inside previous processing window?
        previous_time + processing_duration > time
      end

      private

      # Only process this job if it is still in its processing window, otherwise requeue it to run at the start of the
      # next window, rather than at once. A job that is not saved, such as one run with `perform_now`, runs now, since
      # requeueing it would save it.
      def rocket_job_processing_window_check
        return if new_record? || rocket_job_processing_window_active?

        rocket_job_processing_window_set_run_at
        logger.warn("Processing window closed before job was processed. Job is re-scheduled to run at: #{run_at}")
        self.worker_name ||= "inline"
        requeue!(worker_name)
      end

      # Sets run_at to the start of the next processing window, unless the job is to run inside one: at run_at, when it
      # is later than now, such as after the delay of the Retry plugin, otherwise now. The window that it sets is the
      # next one after that time.
      def rocket_job_processing_window_set_run_at
        time = [run_at, Time.now].compact.max
        return if rocket_job_processing_window_active?(time)

        self.run_at = Fugit::Cron.new(processing_schedule).next_time(time).to_utc_time
      end
    end
  end
end

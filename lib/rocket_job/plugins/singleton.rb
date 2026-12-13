require "active_support/concern"

module RocketJob
  module Plugins
    # Prevent this job from being saved if another is running, queued, or paused.
    module Singleton
      extend ActiveSupport::Concern

      # The states of the jobs that the validation of a job counts as active, see #rocket_job_singleton_active?.
      ACTIVE_STATES = %i[running queued].freeze

      included do
        validate :rocket_job_singleton_check
      end

      class_methods do
        # Returns [Mongoid::Criteria] the jobs that the validation of a job of this class counts as active, see
        # #rocket_job_singleton_active?: those of this class and of its subclasses in the supplied states.
        def rocket_job_singleton_jobs(states = ACTIVE_STATES)
          where(:state.in => states)
        end
      end

      # Returns [true|false] whether another instance of this job is already active
      def rocket_job_singleton_active?
        self.class.with(read: {mode: :primary}) do |conn|
          conn.rocket_job_singleton_jobs.where(:id.ne => id).exists?
        end
      end

      private

      # Validation prevents a new job from being saved while one is already running
      def rocket_job_singleton_check
        return unless (running? || queued? || paused?) && rocket_job_singleton_active?

        errors.add(:state, "Another instance of #{self.class.name} is already running, queued, or paused")
      end
    end
  end
end

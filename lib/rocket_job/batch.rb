require "active_support/concern"
require "rocket_job/batch/callbacks"
require "rocket_job/batch/io"
require "rocket_job/batch/logger"
require "rocket_job/batch/model"
require "rocket_job/batch/state_machine"
require "rocket_job/batch/throttle"
require "rocket_job/batch/throttle_running_workers"
require "rocket_job/batch/worker"
require "rocket_job/batch/categories"
require "rocket_job/batch/contracts"

module RocketJob
  module Batch
    extend ActiveSupport::Concern

    include Model
    include StateMachine
    include Callbacks
    include Logger
    include Worker
    include Categories
    include Contracts
    include Throttle
    include ThrottleRunningWorkers
    include IO

    included do
      # The plugins that the job class included before this module, see .rocket_job_batch_plugin.
      rocket_job_batch_plugins.each { |plugin| class_exec(&plugin) }
    end

    # Returns [Mongoid::Criteria] the running batch jobs of every class: the running jobs with a sub state, which only
    # a batch job has, see Model.
    def self.running_jobs
      RocketJob::Job.running.where(:sub_state.exists => true)
    end

    autoload :LowerPriority, "rocket_job/batch/lower_priority"
    autoload :Performance, "rocket_job/batch/performance"
    autoload :RangeContract, "rocket_job/batch/range_contract"
    autoload :Statistics, "rocket_job/batch/statistics"
    autoload :ThrottleWindows, "rocket_job/batch/throttle_windows"
    autoload :Result, "rocket_job/batch/result"
    autoload :Results, "rocket_job/batch/results"
  end
end

module RocketJob
  # The metrics that Rocket Job records about the jobs it runs. They are named as the OpenTelemetry semantic
  # conventions name them where one exists, and otherwise under `rocket_job`, as Rails Semantic Logger names those of
  # Sidekiq, Solid Queue and Delayed Job. Semantic Logger records them whatever the log level, and they cost almost
  # nothing until the application adds a metric appender, such as `metric: :otlp`.
  #
  # Every metric is recorded through one logger, named `RocketJob`, which Semantic Logger sends as the
  # instrumentation scope, the meter, of the metric: one meter for Rocket Job, never one for each job class, which is
  # a dimension (`rocket_job.job.class`).
  #
  # Each component that sees an event asks this module to record it, giving only what it knows itself, such as the
  # class of a job or when it started: this module alone knows the names, units and dimensions of the metrics.
  #
  # Recorded as they happen:
  #
  # * `messaging.process.duration`: how long the run of a simple job took, its `#perform` and the callbacks around
  #   it, as OpenTelemetry's messaging conventions name the processing of a message.
  # * `messaging.client.sent.messages`: the jobs created, as OpenTelemetry counts the messages that a producer sent.
  # * `rocket_job.queue.duration`: how long a job waited for a worker, from when it became ready to run until a
  #   worker started it.
  # * `rocket_job.job.duration`: how long a job ran, from when it started until it completed, failed or was aborted,
  #   across every worker that worked on it, so for a batch job the time that it took to process all of its slices.
  # * `rocket_job.slice.duration`: how long a worker took to process one slice of a batch job.
  # * `rocket_job.slice.records`: the records of the slices that were processed.
  # * `rocket_job.batch.callback.duration`: how long the `before_batch` or `after_batch` callbacks of a batch job
  #   took.
  # * `rocket_job.throttles`: each time that a throttle held back a job or a slice of a batch job.
  #
  # Reported once in each interval, see .observe_workers, JobCounts and SliceCounts:
  #
  # * `rocket_job.worker.count`: the workers of each server, by whether they are working on a job.
  # * `rocket_job.job.count`, `rocket_job.queue.latency` and `rocket_job.slice.count`: the jobs in each state, how
  #   long the job queued longest has waited, and the slices left to process, read from MongoDB on threads of their
  #   own, so at least one interval old, see Gauges.
  module Metrics
    autoload :Gauges, "rocket_job/metrics/gauges"
    autoload :JobCounts, "rocket_job/metrics/job_counts"
    autoload :SliceCounts, "rocket_job/metrics/slice_counts"

    # OpenTelemetry has no well-known value for Rocket Job, so it is named as the gem is.
    SYSTEM = "rocket_job".freeze

    PROCESS_DURATION        = "messaging.process.duration".freeze
    SENT_MESSAGES           = "messaging.client.sent.messages".freeze
    QUEUE_DURATION          = "rocket_job.queue.duration".freeze
    JOB_DURATION            = "rocket_job.job.duration".freeze
    SLICE_DURATION          = "rocket_job.slice.duration".freeze
    SLICE_RECORDS           = "rocket_job.slice.records".freeze
    BATCH_CALLBACK_DURATION = "rocket_job.batch.callback.duration".freeze
    THROTTLES               = "rocket_job.throttles".freeze
    WORKER_COUNT            = "rocket_job.worker.count".freeze
    JOB_COUNT               = "rocket_job.job.count".freeze
    QUEUE_LATENCY           = "rocket_job.queue.latency".freeze
    SLICE_COUNT             = "rocket_job.slice.count".freeze

    # The dimensions of the metrics, which no sensitive key redacts, see .declare_dimension_keys.
    DIMENSION_KEYS = %w[
      messaging.system.name messaging.operation.name rocket_job.job.class rocket_job.job.state rocket_job.slice.state
      rocket_job.batch.callback.name rocket_job.throttle.name rocket_job.worker.state error.type
    ].freeze

    # The error.type of a job that was aborted, as Rails Semantic Logger names an Active Job job that a callback
    # halted.
    ABORTED = "aborted".freeze

    # OpenTelemetry's value for an error.type that is not known, such as the class of an anonymous exception.
    OTHER = "_OTHER".freeze

    # Thrown by the block of .slice for a slice that was not processed after all, so that it is not recorded.
    SLICE_NOT_PROCESSED = :rocket_job_slice_not_processed

    # Returns [SemanticLogger::Logger] the logger that records every metric of Rocket Job, whose name is their meter.
    def self.logger
      @logger ||= SemanticLogger["RocketJob"]
    end

    # Returns [true|false] whether the metrics are collected: once the application has added a metric appender.
    def self.collecting?
      logger.collecting_metrics?
    end

    # Declares the dimension keys of Rocket Job's metrics safe from SemanticLogger.sensitive_keys, which match keys by
    # substring: an application that filters `:class` or `:name` would otherwise redact `rocket_job.job.class` or
    # `rocket_job.throttle.name`, merging every series of a metric into one. Called as Rocket Job is loaded, before
    # the application adds its appenders, since a metric appender keeps the redaction of what it already holds.
    def self.declare_dimension_keys
      SemanticLogger.safe_dimension_keys |= DIMENSION_KEYS
    end

    # Times the run of a simple job of the supplied class, its `#perform` and the callbacks around it, and returns
    # what the block returns. When the block raises, Semantic Logger adds the class of the exception as error.type.
    def self.process(job_class, &)
      logger.time(PROCESS_DURATION, dimensions: ->(*) { process_dimensions(job_class) }, &)
    end

    # Counts a job of the supplied class that was created.
    def self.created(job_class)
      return unless collecting?

      dimensions = job_dimensions(job_class).merge("messaging.operation.name" => "create")
      logger.increment(SENT_MESSAGES, unit: "{message}", dimensions: dimensions)
    end

    # Records how long a job of the supplied class waited for a worker, from `ready_at`, when it became ready to run,
    # until `started_at`. Never negative, as the clock of the host that created the job can be ahead of this one's.
    # Records nothing without `ready_at`, when it is not known, or without `started_at`.
    def self.queue_wait(job_class, ready_at, started_at = Time.now)
      return unless ready_at && started_at && collecting?

      logger.time(QUEUE_DURATION, duration: milliseconds(started_at - ready_at), dimensions: job_dimensions(job_class))
    end

    # Records how long a job of the supplied class ran, from `started_at` until `ended_at`, when it completed, or
    # failed or was aborted, with an `error_type`. Records nothing for a job that never started.
    def self.job_ended(job_class, started_at, ended_at, error_type = nil)
      return unless started_at && ended_at && collecting?

      dimensions               = job_dimensions(job_class)
      dimensions["error.type"] = error_type if error_type
      logger.time(JOB_DURATION, duration: milliseconds(ended_at - started_at), dimensions: dimensions)
    end

    # Times the processing of one slice of a batch job of the supplied class, and returns what the block returns. When
    # the block raises, the class of the exception is added as error.type, see .class_name.
    #
    # Records nothing when the block throws SLICE_NOT_PROCESSED, and returns nil: for a slice that was not processed
    # after all, such as one whose before_slice callback stopped its job, which its worker gives back to be processed
    # once the job runs again. Semantic Logger's #time cannot leave it out, since it records however the block ends.
    def self.slice(job_class)
      started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      catch(SLICE_NOT_PROCESSED) do
        begin
          result = yield
        rescue Exception => e
          slice_ended(job_class, started, e)
          raise
        end
        slice_ended(job_class, started)
        result
      end
    end

    # Counts the records of a slice of a batch job of the supplied class that were processed.
    def self.slice_records(job_class, count)
      return unless count.to_i.positive? && collecting?

      logger.increment(SLICE_RECORDS, count, unit: "{record}", dimensions: job_dimensions(job_class))
    end

    # Times the named callbacks of a batch job of the supplied class, `:before_batch` or `:after_batch`, and returns
    # what the block returns.
    def self.batch_callback(job_class, name, &)
      logger.time(
        BATCH_CALLBACK_DURATION,
        dimensions: ->(*) { job_dimensions(job_class).merge("rocket_job.batch.callback.name" => name.to_s) },
        &
      )
    end

    # Counts each time that the named throttle held back a job, or a slice of a batch job, of the supplied class.
    def self.throttled(job_class, throttle_name)
      return unless collecting?

      dimensions = job_dimensions(job_class).merge("rocket_job.throttle.name" => throttle_name.to_s)
      logger.increment(THROTTLES, unit: "{throttle}", dimensions: dimensions)
    end

    # Reports the workers of the supplied pool once in each interval, while a metric appender collects the metrics,
    # as `rocket_job.worker.count`, an up-down counter, by `rocket_job.worker.state`: `busy` for those working on a
    # job, and `idle` for those waiting for one. Unlike the job counts, the workers of each server are its own, so the
    # counts of several servers add up.
    #
    # Returns [SemanticLogger::Metric::Observer] whose #remove stops the reports.
    def self.observe_workers(worker_pool)
      logger.observe_metrics do |metrics|
        living = worker_pool.living_count
        busy   = [worker_pool.busy_count, living].min
        metrics.up_down_counter(WORKER_COUNT, busy, unit: "{worker}", dimensions: worker_dimensions("busy"))
        metrics.up_down_counter(WORKER_COUNT, living - busy, unit: "{worker}", dimensions: worker_dimensions("idle"))
      end
    end

    # Reports the jobs in each state, and the slices that the running batch jobs have left, once in each interval,
    # see JobCounts and SliceCounts, which read MongoDB on threads of their own, rather than on the collection thread
    # that calls every observer, see Gauges. Each is its own observer, so that one that raises does not stop the other.
    #
    # Returns [Array<SemanticLogger::Metric::Observer>] the observers, whose #remove stops the reports.
    def self.observe_jobs
      [JobCounts.new, SliceCounts.new].map do |gauges|
        logger.observe_metrics { |metrics| gauges.report(metrics) }
      end
    end

    # Returns [Hash] the dimensions of every metric about a job of the supplied class: a Class, or the name of one, as a
    # job names the class whose code it runs, see Plugins::Job::Model#rocket_job_class_name, which is nil for a class
    # without a name.
    def self.job_dimensions(job_class)
      {"messaging.system.name" => SYSTEM, "rocket_job.job.class" => class_name(job_class)}
    end

    # Returns [String] the name of the supplied class, or a String as it is, or OTHER for a class without a name, or
    # for nil, the name of such a class.
    def self.class_name(klass)
      return klass if klass.is_a?(String)

      klass&.name || OTHER
    end

    def self.process_dimensions(job_class)
      job_dimensions(job_class).merge("messaging.operation.name" => "process")
    end

    def self.worker_dimensions(state)
      {"messaging.system.name" => SYSTEM, "rocket_job.worker.state" => state}
    end

    # Records how long a slice of a batch job of the supplied class took since `started`, a reading of the monotonic
    # clock, see .slice, with the class of the exception that it raised, if any, as error.type.
    def self.slice_ended(job_class, started, exception = nil)
      return unless collecting?

      dimensions               = job_dimensions(job_class)
      dimensions["error.type"] = class_name(exception.class) if exception
      seconds                  = Process.clock_gettime(Process::CLOCK_MONOTONIC) - started
      logger.time(SLICE_DURATION, duration: milliseconds(seconds), dimensions: dimensions)
    end

    def self.milliseconds(seconds)
      [seconds * 1000, 0].max
    end

    private_class_method :process_dimensions, :worker_dimensions, :slice_ended, :milliseconds
  end
end

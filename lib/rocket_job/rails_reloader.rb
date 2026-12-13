module RocketJob
  # Reloads the code that changed in a Rails application that reloads its code (`config.reloading_enabled?`), such
  # as in development, between the passes of the workers of a server, see Worker.reloader, as Sidekiq and Active Job
  # reload it between jobs.
  #
  # After each reload it loads the classes of the application's main autoloader again before any worker reads a job,
  # as Rails does itself after a reload when `config.eager_load` is true. A reload unloads only those, the classes in
  # the autoload paths of the application and its engines, so, as in Rails, the rest of what CLI#eager_load_rails did
  # when the server started, such as running the `before_eager_load` hooks, is not done again. Mongoid keeps a
  # reference to each subclass of RocketJob::Job, which is never reloaded, so until the class of a job is loaded again
  # a worker would read the job with the class that was unloaded, and run the code from before the change.
  class RailsReloader
    include SemanticLogger::Loggable

    # Seconds from one check for a changed file to the next, by all the workers of a server, see #wrap.
    CHECK_INTERVAL = 1

    # Parameters
    #   application: [Rails::Application]
    #     An application that reloads its code.
    #
    #   check_interval: [Numeric]
    #     Seconds from one check for a changed file to the next, by all the workers of the server.
    #     Default: CHECK_INTERVAL
    def initialize(application, check_interval: CHECK_INTERVAL)
      @application    = application
      @check_interval = check_interval
      @mutex          = Mutex.new
      @loaded         = Concurrent::AtomicBoolean.new(true)
      # Otherwise Rails reloads, and this loads, every class before each pass, see #wrap.
      @check          = application.config.reload_classes_only_on_change
      # The monotonic time of the last check for a changed file, nil before the first. Set only under the mutex, and
      # read without it too, see #wrap, so that it is atomic, as `@loaded` is, for every thread that reads it.
      @checked_at     = Concurrent::AtomicReference.new

      loaded     = @loaded
      autoloader = application.autoloaders.main
      reloader   = application.reloader
      # Not loaded from the unload until every class is loaded again, also when one of them fails to load.
      reloader.before_class_unload { loaded.make_false }
      # When Rails eager loads, it registers the same load itself, which then loads none, since this one, registered
      # after it, runs before it.
      reloader.after_class_unload do
        RailsReloader.logger.measure_info("Loaded the application's classes again after a reload") { autoloader.eager_load }
        loaded.make_true
      end
    end

    # Runs one pass of a worker, see Worker#run, in the application's executor, after it reloads the code that
    # changed. A reload waits for the passes that other workers are running to finish, and the passes that they
    # start meanwhile wait for the reload.
    #
    # The reload is not done in the pass, with `application.reloader.wrap`, since Rails would then hold that a change
    # needs a reload until that pass finished, which for a batch job can be Config.re_check_seconds later: every
    # worker that started a pass meanwhile would reload the code again, each once the passes before it finished.
    # Workers check for a change one at a time, so that only the first reloads it, though an Active Job job, which
    # Active Job runs in the reloader itself, can reload it in its pass. They ask the reloader's own check, and only
    # then run the reloader, since that too holds that a reload is needed until such a job finishes.
    #
    # Between them, the workers of a server check for a change at most once every `check_interval` seconds, rather
    # than in every pass: a pass is one simple job, a stretch of a batch job, or one poll when there is no work, and
    # with Rails' default file watcher (`ActiveSupport::FileUpdateChecker`) each check looks at every file that it
    # watches, so several workers running short jobs would look at them many times a second, each waiting for the
    # checks of the others. So a change is picked up by the first pass that starts at least `check_interval` seconds
    # after the last check ended, and a pass that starts sooner runs the code from before it. The first pass checks.
    #
    # A pass that starts between checks, while every class is loaded, does not wait for the mutex, see below: it reads
    # the time of the last check without the mutex. A pass that finds a check due reads the time again once it holds
    # the mutex, since another worker can check while it waits for it, so that only one of them checks. The time is
    # set only under the mutex, once the check, and the reload that it found needed, ended, so that a pass that starts
    # during a check waits for it, rather than run the code from before a change that the check finds, so that the
    # interval is measured between checks, however long one takes, and so that a check that raises, such as a reload
    # after which a class fails to load, is not made again by the next pass, which reloads the code anyway while a
    # class is not loaded.
    #
    # Where Rails reloads the code before every request, rather than when it changed
    # (`config.reload_classes_only_on_change`), the workers do not check for a change, and only an Active Job job
    # reloads it, after which every class is loaded again too.
    #
    # When a class failed to load after the last reload, such as a file with a syntax error, each pass reloads the
    # code again under the mutex, also between checks, which raises until the file is fixed, so that no pass reads a
    # job while its class is not loaded. It looks in the executor first, which waits for a reload that is under way,
    # such as one by an Active Job job, rather than reload the code again once it finished. Since a reload by another
    # worker can start, and fail, after a pass looked, or after it found every class loaded without the mutex, the pass
    # looks again once it holds its share of the executor.
    #
    # Not a `loop`, which would rescue a StopIteration raised by the pass and return nil.
    def wrap
      ran    = false
      result = nil
      until ran
        if check_due? || !@loaded.true?
          @mutex.synchronize do
            check_for_change if check_due?
            @application.reloader.reload! unless @application.executor.wrap { @loaded.true? }
          end
        end
        @application.executor.wrap do
          next unless @loaded.true?

          ran    = true
          result = yield
        end
      end
      result
    end

    private

    # Returns whether a pass checks for a change: where Rails reloads the code when it changed, once `check_interval`
    # seconds have passed since the last check by any worker, and before the first.
    def check_due?
      return false unless @check

      checked_at = @checked_at.get
      checked_at.nil? || monotonic_time - checked_at >= @check_interval
    end

    # Reloads the code when it changed, then notes when it checked, also when the reload raised. Called only under the
    # mutex.
    def check_for_change
      @application.reloader.wrap { nil } if @application.reloader.check.call
    ensure
      @checked_at.set(monotonic_time)
    end

    def monotonic_time
      Process.clock_gettime(Process::CLOCK_MONOTONIC)
    end
  end
end

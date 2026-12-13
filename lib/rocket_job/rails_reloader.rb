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

    # Parameters
    #   application: [Rails::Application]
    #     An application that reloads its code.
    def initialize(application)
      @application = application
      @mutex       = Mutex.new
      @loaded      = Concurrent::AtomicBoolean.new(true)
      # Otherwise Rails reloads, and this loads, every class before each pass, see #wrap.
      @check       = application.config.reload_classes_only_on_change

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
    # Where Rails reloads the code before every request, rather than when it changed
    # (`config.reload_classes_only_on_change`), the workers do not check for a change, and only an Active Job job
    # reloads it, after which every class is loaded again too.
    #
    # When a class failed to load after the last reload, such as a file with a syntax error, it reloads the code
    # again, which raises until the file is fixed, so that no pass reads a job while its class is not loaded. It looks
    # in the executor, which waits for a reload that is under way, such as one by an Active Job job, rather than
    # reload the code again once it finished. Since a reload by another worker can start, and fail, before the pass
    # holds its share of the executor, the pass checks again once it does.
    #
    # Not a `loop`, which would rescue a StopIteration raised by the pass and return nil.
    def wrap
      ran    = false
      result = nil
      until ran
        @mutex.synchronize do
          @application.reloader.wrap { nil } if @check && @application.reloader.check.call
          @application.reloader.reload! unless @application.executor.wrap { @loaded.true? }
        end
        @application.executor.wrap do
          next unless @loaded.true?

          ran    = true
          result = yield
        end
      end
      result
    end
  end
end

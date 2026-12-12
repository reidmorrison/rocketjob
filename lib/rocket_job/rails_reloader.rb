module RocketJob
  # Reloads the code that changed in a Rails application that reloads its code, such as in development, between the
  # passes of the workers of a server, see Worker.reloader, as Sidekiq and Active Job reload it between jobs.
  #
  # After each reload it loads every class again, see CLI#boot_rails, before any worker reads a job, as Rails does
  # itself when `config.eager_load` is true. Mongoid keeps a reference to each subclass of RocketJob::Job, which is
  # never reloaded, so until the class of a job is loaded again a worker would read the job with the class that was
  # unloaded, and run the code from before the change.
  class RailsReloader
    include SemanticLogger::Loggable

    # Parameters
    #   application: [Rails::Application]
    #     An application that reloads its code, see `config.reloading_enabled?`.
    def initialize(application)
      @application = application
      @mutex       = Mutex.new
      # Rails already loads every class again after each reload when it eager loads.
      return if application.config.eager_load

      autoloader = application.autoloaders.main
      application.reloader.after_class_unload do
        RailsReloader.logger.measure_info("Loaded every class again after a reload") { autoloader.eager_load }
      end
    end

    # Runs one pass of a worker, see Worker#run, in the application's executor, after it reloads the code that
    # changed. A reload waits for the passes that other workers are running to finish, and the passes that they
    # start meanwhile wait for the reload.
    #
    # The reload is not done in the pass, with `application.reloader.wrap`, since Rails would then hold that a change
    # needs a reload until that pass finished, which for a batch job can be Config.re_check_seconds later: every
    # worker that started a pass meanwhile would reload the code again, each once the passes before it finished.
    # Workers check for a change one at a time, so that only the first reloads it.
    def wrap(&)
      @mutex.synchronize { @application.reloader.wrap { nil } }
      @application.executor.wrap(&)
    end
  end
end

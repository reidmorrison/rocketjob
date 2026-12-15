require "concurrent"
require "fileutils"
require "uri"
module RocketJob
  class DirmonEntry
    include Plugins::Document
    include Plugins::StateMachine

    # The archive directory of an entry that does not set its own `archive_directory`, whether or not its job defines
    # #upload.
    class_attribute :default_archive_directory
    self.default_archive_directory = "archive".freeze

    # Number of seconds that the storage of an entry, such as an SFTP server, can be unavailable before the
    # entry fails. Until then the entry is scanned again on each run, see #storage_unavailable!.
    # Set to 0 to fail an entry the first time that its storage is unavailable.
    class_attribute :max_unavailable_seconds
    self.max_unavailable_seconds = 3600

    store_in collection: "rocket_job.dirmon_entries"

    # User defined name used to identify this DirmonEntry in the Web Interface.
    field :name, type: String

    # Pattern for finding files
    #
    # Example: All files ending in '.csv' in the input_files/process1 directory
    #   input_files/process1/*.csv
    #
    # Example: All files in the input_files/process1 directory and all sub-directories
    #   input_files/process2/**/*
    #
    # Example: All files in the input_files/process2 directory with .csv or .txt extensions
    #   input_files/process2/*.{csv,txt}
    #
    # For details on valid pattern values, see: http://ruby-doc.org/core-2.2.2/Dir.html#method-c-glob
    #
    # Note
    # - If there is no '*' in the pattern then an exact filename match is expected
    # - The pattern is not validated to ensure the path exists, it will be validated against the
    #   `whitelist_paths` when processed by DirmonJob
    field :pattern, type: String

    # Job to enqueue for processing for every file that matches the pattern
    #
    # Example:
    #   "ProcessItJob"
    field :job_class_name, type: String

    # Any job properties to set
    #
    # Example, override the default job priority:
    #   { priority: 45 }
    field :properties, type: Hash, default: {}

    # Archive directory to move each file to before its job is started, so that the file is not processed again,
    # under its name prefixed with the id of its job, see #later.
    #
    # A relative archive directory, such as the default `archive`, is relative to the directory of each file, where it
    # is created when needed, such as `in/east/archive` for the file `in/east/orders.csv`. An absolute one, such as
    # `/data/archive` or `sftp://sftp.example.org/archive`, holds the files of every directory, without their
    # sub-directories.
    field :archive_directory, type: String, default: default_archive_directory

    # If this DirmonEntry is in the failed state, exception contains the cause
    embeds_one :exception, class_name: "RocketJob::JobException"

    #
    # Read-only attributes
    #

    # Current state, as set by the state machine. Do not modify directly.
    field :state, type: Mongoid::StringifiedSymbol, default: :pending

    # When the storage of this entry could not be reached, the time that it was first unavailable,
    # see #storage_unavailable!. Cleared once a scan succeeds, or the entry is enabled again.
    field :unavailable_at, type: Time

    # Unique index on pattern to help prevent two entries from scanning the same files
    index({pattern: 1}, background: true, unique: true)

    before_validation :strip_whitespace
    validates_presence_of :pattern, :job_class_name, :archive_directory
    validate :url_pattern_without_dot_directories
    validate :job_class_can_be_started
    validate :job_has_properties
    after_initialize :convert_saved_properties, unless: :new_record?
    validates_uniqueness_of :pattern
    # The name is optional, so any number of entries can leave it out, or blank, as a web form submits it.
    validates_uniqueness_of :name, allow_blank: true

    # State Machine events and transitions
    #
    # :pending  -> :enabled  (enable)
    # :enabled  -> :disabled (disable)
    #           -> :failed   (fail)
    # :failed   -> :enabled  (enable)
    #           -> :disabled (disable)
    # :disabled -> :enabled  (enable)
    aasm column: :state, whiny_persistence: true do
      # DirmonEntry is `pending` until it is approved
      state :pending, initial: true

      # DirmonEntry is Enabled and will be included by DirmonJob
      state :enabled

      # DirmonEntry failed during processing and requires manual intervention
      # See the exception for the reason for failing this entry
      # For example: access denied, whitelist_path security violation, etc.
      state :failed

      # DirmonEntry has been manually disabled
      state :disabled

      event :enable, before: :clear_unavailable_at do
        transitions from: :pending, to: :enabled
        transitions from: :disabled, to: :enabled
        transitions from: :failed, to: :enabled
      end

      event :disable do
        transitions from: :enabled, to: :disabled
        transitions from: :failed, to: :disabled
      end

      event :fail, before: :set_exception do
        transitions from: :enabled, to: :failed
      end
    end

    # Security Settings
    #
    # A whitelist of paths from which to process files.
    # This prevents accidental or malicious `pattern`s from processing files from anywhere
    # in the system that the user under which Dirmon is running can access.
    #
    # All resolved `pattern`s must start with one of the whitelisted path, otherwise they will be rejected
    #
    # Note:
    # - If no whitelist paths have been added, then a whitelist check is _not_ performed
    # - Relative paths can be used, but are not considered safe since they can be manipulated
    # - These paths should be assigned in an initializer and not editable via the Web UI to ensure
    #   that they are not tampered with
    #
    # Default: [] ==> Do not enforce whitelists
    #
    # Returns [Array<String>] a copy of the whitelisted paths
    def self.get_whitelist_paths
      whitelist_paths.dup
    end

    # Add a path to the whitelist
    # Raises: IOStreams::Errors::NotFound when the path does not exist
    def self.add_whitelist_path(path)
      # Confirms that path exists
      path = IOStreams.path(path).realpath.to_s
      whitelist_paths << path
      whitelist_paths.uniq!
      path
    end

    # Deletes a path from the whitelist paths
    # Raises: IOStreams::Errors::NotFound when the path does not exist
    def self.delete_whitelist_path(path)
      # Confirms that path exists
      path = IOStreams.path(path).realpath.to_s
      whitelist_paths.delete(path)
      whitelist_paths.uniq!
      path
    end

    # Yields [IOStreams::Path] for each file found that matches the current pattern, by its real path, apart from a
    # local file that is a symbolic link, see #symbolic_link?, a file in the archive directory, see #archived?, and a
    # file that is not within the whitelisted paths, see #whitelisted?.
    def each
      SemanticLogger.named_tagged(dirmon_entry: id.to_s) do
        archives = absolute_archive_directories
        starts   = pattern_directories
        # Case insensitive filename matching
        IOStreams.each_child(pattern) do |path|
          if symbolic_link?(path)
            logger.warn("Skipping file: #{RocketJob.path_display_name(path)} since it is a symbolic link, which can " \
                        "refer to a file anywhere")
            next
          end

          path = existing_realpath(path)
          next unless path

          # Skip the files that were moved to the archive directory, which the pattern can match.
          next if archived?(path, archives, starts)

          # Security check?
          unless whitelisted?(path)
            whitelist = whitelist_paths.map { |whitepath| RocketJob.path_display_name(whitepath) }.join(", ")
            logger.warn "Skipping file: #{RocketJob.path_display_name(path)} since it is not in any of the whitelisted paths: #{whitelist}"
            next
          end

          yield(path)
        end
      end
    end

    # Set exception information for this DirmonEntry and fail it
    def set_exception(worker_name, exc_or_message)
      self.exception = JobException.from_failure(
        exc_or_message,
        worker_name: worker_name,
        class_name:  "RocketJob::DirmonEntryException"
      )
    end

    # Records that the storage of this entry could not be reached, such as an SFTP server that is restarting,
    # see IOStreams::Errors::Unavailable, so that the entry is scanned again on the next run.
    #
    # Fails this entry once its storage has been unavailable for longer than `max_unavailable_seconds`, since the
    # failure may not be temporary, for example when a server stays down.
    def storage_unavailable!(worker_name, exception)
      self.unavailable_at ||= Time.now
      unavailable_seconds = Time.now - unavailable_at
      if unavailable_seconds < max_unavailable_seconds
        logger.warn("Dirmon Entry: #{id} storage is unavailable. Scanning it again on the next run.", exception)
      else
        logger.error(
          "Dirmon Entry: #{id} storage has been unavailable for #{unavailable_seconds.round} seconds. " \
          "Moved to `failed` state to prevent processing again without manual intervention.",
          exception
        )
        fail(worker_name, exception)
      end
      save(validate: false)
    end

    # Records that the storage of this entry was available for a scan, which ends any outage,
    # see #storage_unavailable!.
    def storage_available!
      return if unavailable_at.nil?

      self.unavailable_at = nil
      save(validate: false)
    end

    # Returns [String] the pattern to show, for example in a web interface, which leaves out any credentials,
    # such as the user name and password of `sftp://user:password@host/in/*.csv`, see RocketJob.pattern_display_name.
    def pattern_display_name
      RocketJob.pattern_display_name(pattern)
    end

    # Returns [String] the archive directory to show, without any credentials, see #pattern_display_name.
    def archive_directory_display_name
      RocketJob.path_display_name(archive_directory)
    end

    # Returns [Hash] the properties to show, with each path or url that the job class holds in them shown without
    # any credentials, see RocketJob::Plugins::Job::Model.display_properties. The properties are shown as stored when
    # the job class is not defined, or is not a Rocket Job, such as a job class name that names another class, since
    # then it cannot say which of them are paths.
    def display_properties
      klass = job_class
      klass.is_a?(Class) && klass <= RocketJob::Job ? klass.display_properties(properties) : properties
    end

    # Returns [RocketJob::DirmonEntry] a new, unsaved, pending entry with the settings of this entry, such as its
    # job class and properties, overridden by the supplied attributes, which usually include a new name and pattern.
    #
    # Only the settings in REPLICATED_ATTRIBUTES are copied, not what happened to this entry, such as its state,
    # why it failed, or when its storage became unavailable.
    #
    # The name and pattern must each be unique, so the replica is not valid until both are changed. They are copied
    # so that, for example, a web interface can show them to be edited.
    def replicate(**attributes)
      entry = self.class.new(self.attributes.slice(*REPLICATED_ATTRIBUTES).deep_dup)
      entry.assign_attributes(attributes)
      entry
    end

    # Returns the Job to be created.
    def job_class
      return if job_class_name.nil?

      job_class_name.constantize
    rescue NameError
      nil
    end

    # Archives the file, then kicks off a file upload job to upload the archived file.
    #
    # A file whose name is not valid UTF-8, such as a Latin-1 name, is archived under a name that is, see
    # #archive_file_name, since the job holds the name of the archived file. The job's original file name shows
    # each byte that is not valid UTF-8 as `\xHH`, see #file_display_name.
    #
    # Returns [RocketJob::Jobs::UploadFileJob] the job, or nil when the file was removed after it was found.
    #
    # Raises ArgumentError, and leaves the file where it is, when the UploadFileJob cannot start the job class, such as
    # a class that changed after this entry was saved, or cannot build the job from this entry's properties, such as
    # a category that the job class does not define, see RocketJob::Jobs::UploadFileJob.job_errors. A class that this
    # server does not load is left for the UploadFileJob to start.
    def later(iopath)
      messages = RocketJob::Jobs::UploadFileJob.job_errors(job_class_name, properties)
      raise(ArgumentError, messages.join(", ")) if messages.any?

      job_id       = BSON::ObjectId.new
      archive_path = archive_iopath(iopath).join("#{job_id}_#{archive_file_name(iopath)}")
      return unless archive_file(iopath, archive_path)

      original_file_name = file_display_name(iopath)
      job                = RocketJob::Jobs::UploadFileJob.create!(
        job_class_name:     job_class_name,
        properties:         properties,
        description:        "#{name}: #{RocketJob.valid_utf8(iopath.basename)}",
        upload_file_name:   archive_path,
        original_file_name: original_file_name,
        job_id:             job_id
      )

      logger.info(
        message: "Created RocketJob::Jobs::UploadFileJob",
        payload: {
          dirmon_entry_name:  name,
          upload_file_name:   RocketJob.path_display_name(archive_path),
          original_file_name: original_file_name,
          job_class_name:     job_class_name,
          downstream_job_id:  job_id.to_s,
          upload_job_id:      job.id.to_s
        }
      )
      job
    end

    # Returns [String] the name of a file that this entry found, to save and log: its display name, see
    # RocketJob.path_display_name, or, when the path cannot build one, its path without its host or any
    # credentials, so that each file still has a name of its own, which ends with its extensions, such as `.csv.gz`.
    def file_display_name(iopath)
      name = RocketJob.path_display_name(iopath)
      name == RocketJob::INVALID_PATH_DISPLAY_NAME ? RocketJob.valid_utf8(iopath.path) : name
    end

    private

    # The settings of an entry, which #replicate copies. A new field is not copied unless it is added here.
    REPLICATED_ATTRIBUTES = %w[name pattern job_class_name properties archive_directory].freeze
    private_constant :REPLICATED_ATTRIBUTES

    # An entry that is enabled again starts a new period in which its storage can be unavailable.
    def clear_unavailable_at
      self.unavailable_at = nil
    end

    # strip whitespaces from all variables that reference paths or patterns
    def strip_whitespace
      self.pattern           = pattern.strip unless pattern.nil?
      self.archive_directory = archive_directory.strip unless archive_directory.nil?
    end

    class_attribute :whitelist_paths
    self.whitelist_paths = Concurrent::Array.new

    # Returns [true|false] whether the supplied file, found by its real path, is in an archive directory, which a file
    # is moved to when its job is queued, see #archive_iopath, or in a directory within it: within the supplied
    # absolute ones, see #absolute_archive_directories, otherwise within a directory named as the relative
    # `archive_directory`, see #archive_directory_names, below the directory that the pattern starts in, one of the
    # supplied ones, see #pattern_directories. A directory above it with the same name, such as `archive` in the
    # pattern `/srv/archive/incoming/*.csv`, does not make its files archived, nor does a file or directory whose name
    # only starts with the same characters, such as `archived_orders.csv` or `archive_2026`.
    def archived?(path, archives, starts)
      return archives.any? { |archive| name_within(path, archive) } if archives

      archive = archive_directory_names
      return false unless archive

      directory = path.directory
      names     = starts.lazy.filter_map { |start| name_within(directory, start) }.first || directory.to_s
      "/#{names}/".include?("/#{archive}/")
    end

    # Returns [String] the names of the directories of the relative `archive_directory` that a recursive pattern finds
    # the archived files in: without its `.` directories, and the `..` directories that it starts with, which name a
    # directory above that of each file, such as `archive` for `../archive`, which archives the file
    # `/in/east/orders.csv` in `/in/archive`. Nil when it names no directory of its own, such as `.` or `..`.
    def archive_directory_names
      names = IOStreams.path(archive_name).cleanpath.to_s.split("/").drop_while { |name| name == ".." }
      names.join("/") unless names.empty? || names == ["."]
    end

    # Returns [String] the name of the supplied path relative to the supplied directory, such as `archive` for
    # `sftp://host/in/archive` in `sftp://user@host/in`, empty for the directory itself, or nil when the path is not
    # within the directory, or is in another store. IOStreams compares them, since it knows which parts of a name
    # identify a file: their stores and their decoded names, without the user name of a url, which the files that it
    # lists do not have, see IOStreams::Path#relative_path_from.
    def name_within(path, directory)
      name = path.relative_path_from(directory)
      return if name == ".." || name.start_with?("../")

      name == "." ? "" : name
    rescue ArgumentError
      nil
    end

    # Returns [Array<IOStreams::Path>] the directory that the pattern starts in, before its first wildcard, as it is
    # written and by its real path, see #absolute_archive_directories, since the files that a scan finds are compared
    # by their real paths.
    def pattern_directories
      fixed     = pattern.to_s[/\A[^*?\[{]*/]
      directory = IOStreams.path(fixed.end_with?("/") ? fixed.delete_suffix("/") : File.dirname(fixed))
      [directory, real_directory(directory)].compact.uniq
    end

    # Returns [Array<IOStreams::Path>] an absolute `archive_directory`, as it is set and by its real path, since the
    # files that a scan finds are compared by their real paths, such as when it is reached through a symbolic link, or
    # nil when it is relative.
    def absolute_archive_directories
      archive = IOStreams.path(archive_name)
      return if archive.relative?

      [archive, real_directory(archive)].compact.uniq
    end

    # Returns [IOStreams::Path] the real path of the supplied directory, or nil when it does not exist yet, or its store
    # has no real paths.
    def real_directory(path)
      path.realpath
    rescue StandardError, NotImplementedError
      nil
    end

    # Returns [String] the archive directory, without a leading `./` or a trailing `/`.
    def archive_name
      (archive_directory || self.class.default_archive_directory).delete_prefix("./").delete_suffix("/")
    end

    # Returns [true|false] whether the supplied file, found by its real path, is within one of the whitelisted paths,
    # or no path is whitelisted. IOStreams compares them, see #name_within, so that a file is within a whitelisted url
    # with a user name, such as `sftp://user@host/in`, which IOStreams lists without it, and not within a directory
    # whose name only starts with the same characters, such as `/data/inbox` for `/data/in`.
    #
    # A file whose name has a `.` or `..` directory never is, since its name can start with a whitelisted path and still
    # name a file elsewhere, such as `sftp://host/allowed/../secret/a.csv`: a store other than a local disk, such as
    # SFTP, has no real paths, so its files keep the names that the pattern gave them. Its name is split with each byte
    # that is not valid UTF-8 replaced, such as the Latin-1 `é` of `café.csv`, which could not be split otherwise.
    def whitelisted?(path)
      return true if whitelist_paths.empty?
      return false if dot_directory?(path.to_s.scrub.split("/"))

      whitelist_paths.any? { |whitepath| name_within(path, whitepath) }
    end

    # The names of a path that do not name a directory of their own: the directory itself, and the one above it.
    DOT_DIRECTORIES = %w[. ..].freeze
    private_constant :DOT_DIRECTORIES

    # Returns [true|false] whether any of the supplied names of the parts of a path is `.` or `..`.
    def dot_directory?(names)
      names.intersect?(DOT_DIRECTORIES)
    end

    # Validates that a url pattern, such as `sftp://host/in/*.csv`, has no `.` or `..` directory, such as
    # `sftp://host/allowed/../secret/*.csv`, also percent-encoded, since its store has no real paths that resolve them,
    # see #whitelisted?. Decoded before it is split into names, since IOStreams decodes an encoded `/` into a separator,
    # such as that of `..%2Fsecret`, and split with each byte that is not valid UTF-8 replaced, such as the Latin-1 `é`
    # of `caf%E9`. A local pattern can, since the files that it finds are compared by their real paths. A pattern that
    # IOStreams cannot split is left for the scan to fail.
    def url_pattern_without_dot_directories
      return unless pattern.to_s.include?("://")

      names = URI.decode_uri_component(IOStreams.display_name(pattern)).scrub.split("/")
      errors.add(:pattern, "cannot have a `.` or `..` directory in a url") if dot_directory?(names)
    rescue ArgumentError
      nil
    end

    # Returns [true|false] whether the supplied file is a symbolic link on a local disk, which #each skips rather than
    # follows, since the file that it refers to can be anywhere, and would be moved from there, and processed. The files
    # in a directory that a symbolic link refers to, such as a watched directory, are not links themselves.
    def symbolic_link?(path)
      path.is_a?(IOStreams::Paths::File) && ::File.symlink?(path.path)
    end

    # Returns [IOStreams::Path] the real path of the supplied file, or nil when it was removed after it was found,
    # whichever storage it is on.
    def existing_realpath(path)
      path.realpath
    rescue IOStreams::Errors::NotFound
      logger.info("Skipping file: #{RocketJob.path_display_name(path)} since it no longer exists")
      nil
    end

    # Returns [String] the name to archive the file under: its own name, with each byte that is not valid UTF-8, such
    # as the `é` of a Latin-1 name, replaced with U+FFFD, since MongoDB only stores UTF-8, and the job holds the name
    # of the archived file, see RocketJob.valid_utf8. Not shown as `\xHH`, since a `\` separates the directories of a
    # path on Windows. The job id that prefixes it keeps it unique.
    def archive_file_name(iopath)
      RocketJob.valid_utf8(iopath.basename, replacement: "\uFFFD")
    end

    # Moves the file to the archive path.
    #
    # Returns [true|false] whether the file was moved, false when it was removed after it was found, or when this
    # process may not move it, whichever storage it is on, such as from a directory that it cannot write to, also when
    # that denies the creation of a relative archive directory within it, see #archive_denied_by_directory?. The file
    # is then left where it is, for the next scan, and a move that copies it, such as on S3 or SFTP, deletes the copy,
    # see IOStreams::Path#move_to.
    #
    # Raises IOStreams::Errors::NotFound when the file still exists, since then it is the archive path that was
    # not found, for example when its S3 bucket does not exist, and IOStreams::Errors::PermissionDenied when this
    # process may not write to an archive directory that exists, or one elsewhere.
    def archive_file(iopath, archive_path)
      iopath.move_to(archive_path)
      true
    rescue IOStreams::Errors::NotFound
      raise if iopath.exist?

      logger.info("Skipping file: #{RocketJob.path_display_name(iopath)} since it no longer exists")
      false
    rescue IOStreams::Errors::PermissionDenied => e
      raise unless e.display_name == iopath.display_name || archive_denied_by_directory?(iopath)

      logger.warn("Skipping file: #{RocketJob.path_display_name(iopath)} since it cannot be moved to the archive " \
                  "directory: #{e.message}")
      false
    end

    # Returns [true|false] whether the archive directory is within the directory of each file, since it is relative,
    # see #archive_iopath.
    def archive_within_directory?
      IOStreams.path(archive_name).relative?
    end

    # Returns [true|false] whether the directory of the supplied file denied the move of the file to the archive
    # directory within it, see #archive_within_directory?: the nearest of the archive directory and the directories
    # between them that exists is the directory of the file, so that the archive directory would be created in it. A
    # directory between them, or an archive directory, that exists, but may not be written to, fails the entry
    # instead, as an archive directory elsewhere does. False, so that the move's own error is raised, when the storage
    # cannot answer.
    def archive_denied_by_directory?(iopath)
      return false unless archive_within_directory?

      directory = iopath.directory
      nearest   = archive_iopath(iopath)
      nearest   = nearest.directory until nearest.to_s == directory.to_s || nearest.exist? || nearest.directory.to_s == nearest.to_s
      nearest.to_s == directory.to_s
    rescue IOStreams::Errors::StorageError, IOStreams::Errors::AccessDenied
      false
    end

    # Returns [IOStreams::Path] the archive directory of the supplied file, without creating it: within the directory of
    # the file when `archive_directory` is relative, see #archive_within_directory?, otherwise as it is, without a
    # leading `./` or a trailing `/`, see #archive_name.
    def archive_iopath(iopath)
      archive_within_directory? ? iopath.directory.join(archive_name) : IOStreams.path(archive_name)
    end

    # Validates that the job class is defined, and that the UploadFileJob that each file starts can start it, see
    # RocketJob::Jobs::UploadFileJob.job_class_errors, so that an entry whose files would be archived without a job is
    # not saved.
    def job_class_can_be_started
      return if job_class_name.nil?

      RocketJob::Jobs::UploadFileJob.job_class_errors(job_class_name).each do |message|
        errors.add(:job_class_name, message)
      end
    end

    # Converts the properties that were saved before Rocket Job v8, such as an input category's `mode`, which v8
    # replaced, as the job class reads them, see RocketJob::Plugins::Job::Model.convert_saved_properties. Setting them
    # changes this entry, so that saving it saves them. Kept as they are when the job class is not loaded.
    def convert_saved_properties
      klass = job_class
      return unless klass.respond_to?(:convert_saved_properties) && properties.is_a?(Hash)

      converted       = klass.convert_saved_properties(properties)
      self.properties = converted unless converted == properties
    end

    # Can the properties build the job, such as each being one that the job has? The job class decides, see
    # RocketJob::Plugins::Job::Model.property_errors, so that an entry whose files would all fail is not saved.
    def job_has_properties
      klass = job_class
      return unless klass.respond_to?(:property_errors)

      klass.property_errors(properties).each { |message| errors.add(:properties, message) }
    end
  end
end

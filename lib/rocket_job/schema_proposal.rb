module RocketJob
  # The schema proposed to replace the deprecated options of one category, see RocketJob::Category::Base#schema, of a
  # job class, a saved job, a Dirmon entry or an UploadFileJob, so that each can be moved to a schema before Rocket Job
  # 8 removes those options. A category proposes its own, see RocketJob::Category::Input#schema_proposal, from what
  # its options did in Rocket Job 7.0, which is not always what they say.
  #
  # A proposal changes nothing: review it, read a recent file with it, see #dry_run, and apply it, since a schema reads
  # some files differently from the options that it replaces. Apply one for a saved job, Dirmon entry or
  # UploadFileJob with #apply, or `bin/rails rocket_job:upgrade:apply`, see RocketJob::Upgrade.apply, and one for a job
  # class by changing its code.
  #
  # Example, from a console of the application, once its job classes are loaded:
  #   puts RocketJob::SchemaProposal.report
  class SchemaProposal
    # What to check in the files of any category moved to a schema, since a schema reads them differently.
    FILE_CHECKS = [
      "A row with more values than the columns of its file raises IOStreams::Errors::InvalidHeader. Before, the " \
      "values after the last column were ignored.",
      "Two columns that cleanse to one name raise IOStreams::Errors::InvalidHeader. Before, the last one won.",
      "Text that is not valid UTF-8 raises IOStreams::Errors::InvalidEncoding, unless an encoding is set on the " \
      "path that is uploaded. Before, every character that was not ASCII was removed.",
      "A column whose name only loosely matches a field, such as firstname for first_name, is read. Before, it was " \
      "dropped.",
      "The keys of each record are in the order of the fields. Before, they were in the order of the file."
    ].freeze

    # The states of a saved job that can still run, and so read its categories.
    RUNNABLE_JOB_STATES = %w[queued running paused failed].freeze

    # Returns [String] where the category is, such as "ImportJob, input category main".
    attr_reader :where

    # Returns [RocketJob::Category::Input|RocketJob::Category::Output] the category that the proposal is for, as it is.
    attr_reader :category

    # Returns [Hash] the settings that replace the deprecated options, by name, such as
    # `{"allowed_columns" => nil, "schema" => {...}}`: a deprecated option is set to its default, and the schema to the
    # one proposed. Empty when the category needs no change of its own, such as a job that is already running.
    attr_reader :changes

    # Returns [Array<String>] what to check before applying the proposal, or why there is none.
    attr_reader :notes

    # Returns [String|nil] why the deprecated options could not be translated into a schema, which then needs to be
    # written by hand, or nil when they could.
    attr_reader :error

    # Returns [RocketJob::DirmonEntry|RocketJob::Job|nil] the saved Dirmon entry, UploadFileJob or job whose category
    # it is for, which applies it, see #apply, or nil for a job class, whose code is changed by hand. Set by the owner
    # that proposes it, such as RocketJob::DirmonEntry#schema_proposals.
    attr_accessor :owner

    def initialize(where:, category: nil, changes: {}, notes: [], error: nil)
      @where    = where
      @category = category
      @changes  = changes
      @notes    = notes
      @error    = error
    end

    # Returns [Array<String>] what to check before applying it, see #notes, as RocketJob::Upgrade.apply shows it.
    def checks
      notes
    end

    # Returns [BSON::ObjectId|nil] the id of the owner, see #owner, such as to apply only the proposals of one Dirmon
    # entry, see RocketJob::Upgrade.apply.
    def owner_id
      owner&.id
    end

    # Returns [true|false] whether #apply can apply it: it has changes, and no error, and is for a saved owner, see
    # #owner, rather than a job class.
    def applicable?
      error.nil? && changes.any? && owner.respond_to?(:apply_schema_proposal)
    end

    # Sets the changes, see #changes, in the category of the owner that it is for, see #owner, which saves it unless
    # `save` is false, so that the changes can be shown without making them.
    #
    # Returns [Array<Hash>] what the owner held for the category before and after, such as the properties of a Dirmon
    # entry, see RocketJob::DirmonEntry#apply_schema_proposal.
    #
    # Raises ArgumentError when it cannot be applied, see #applicable?, or when the category that it proposes is not
    # valid, see #proposed_category. The owner raises when it cannot save the changes, such as a job that a worker
    # started meanwhile.
    def apply(save: true)
      raise(ArgumentError, "#{where}: #{error || 'Nothing to apply'}") if error || changes.empty?
      raise(ArgumentError, "#{where}: Change the code of the job class") unless applicable?

      proposed = proposed_category
      raise(ArgumentError, "#{where}: #{proposed.errors.full_messages.join(', ')}") unless proposed.valid?

      owner.apply_schema_proposal(self, save: save)
    end

    # Sets the changes, see #changes, in the supplied category, such as a saved job's own, see
    # RocketJob::Batch::Categories#apply_schema_proposal, and returns it.
    def apply_to(category)
      changes.except("schema").each_pair { |name, value| category.public_send(:"#{name}=", value) }
      category.schema = schema if schema
      category
    end

    # Returns [Array<RocketJob::SchemaProposal>] the proposals for every batch job class that is loaded, see
    # RocketJob::Batch::Categories::ClassMethods#schema_proposals, every saved job that can still run, of a class that
    # proposes schemas or that is not loaded, see RocketJob::Plugins::Job::Model#schema_proposals and
    # RocketJob::Plugins::Job::Model::ClassMethods#proposes_schemas?, and every Dirmon entry, see
    # RocketJob::DirmonEntry#schema_proposals. In an application that loads its classes lazily, such as Rails in
    # development, load them first, for example with `Rails.application.eager_load!` and
    # `Zeitwerk::Loader.eager_load_all`, see the `rocket_job:upgrade:load_classes` rake task.
    def self.all
      proposals = []
      RocketJob::Job.descendants.sort_by(&:to_s).each do |klass|
        next unless klass.name && klass.respond_to?(:schema_proposals)

        proposals.concat(owned_by(klass.name) { klass.schema_proposals })
      end
      # A saved job whose class is not loaded is read, to say that its class cannot be loaded.
      without_proposals = [RocketJob::Job, *RocketJob::Job.descendants].reject(&:proposes_schemas?)
      RocketJob::Job.collection.find(
        "state" => {"$in" => RUNNABLE_JOB_STATES},
        "_type" => {"$nin" => without_proposals.map(&:discriminator_value)}
      ).each do |document|
        where = "Job #{document['_id']}"
        proposals.concat(owned_by(where) { saved_job_proposals(document, where) })
      end
      RocketJob::DirmonEntry.each do |entry|
        proposals.concat(owned_by("Dirmon entry #{entry.name.inspect} #{entry.id}") { entry.schema_proposals })
      end
      proposals
    end

    # Returns [Array<RocketJob::SchemaProposal>] the proposals of one owner, which the block returns, or one that says
    # why its categories could not be read, such as a category property that its job class does not have, so that one
    # of them does not stop the others from being listed.
    def self.owned_by(where)
      yield
    rescue StandardError => e
      [unreadable(where, e)]
    end
    private_class_method :owned_by

    # Returns [RocketJob::SchemaProposal] a proposal at the supplied place that says why its categories could not be
    # read, from the supplied exception, such as for a category property that its job class does not have. For an owner
    # of proposals, such as a saved job or a Dirmon entry, to answer what its #schema_proposals raised.
    def self.unreadable(where, exception)
      new(where: where, error: "Its categories could not be read: #{exception.class}: #{exception.message}")
    end

    # Returns [String] the proposals, see .all, and what to check in the files of every category moved to a schema, to
    # print, or "No deprecated category options were found." when there are none.
    def self.report(proposals = all)
      return "No deprecated category options were found." if proposals.empty?

      checks = FILE_CHECKS.map { |check| "  - #{check}" }
      [*proposals.map(&:to_s), "For every category moved to a schema, check its files, see #dry_run:", *checks].join("\n\n")
    end

    # Returns [Array<RocketJob::SchemaProposal>] the proposals of the saved job that the supplied document holds, or one
    # at the supplied place that says that its class cannot be loaded in this process. Each document is read on its own,
    # so that one whose class cannot be loaded does not stop the others from being read. What else reading the job, or
    # its proposals, raises is not rescued here, so that .all lists it as an error of the job.
    def self.saved_job_proposals(document, where)
      job = Mongoid::Factory.from_db(RocketJob::Job, document)
    rescue Mongoid::Errors::UnknownModel
      [new(where: where, notes: ["Its class cannot be loaded, so its categories cannot be read."])]
    else
      job.schema_proposals
    end
    private_class_method :saved_job_proposals

    # Returns [Hash] the schema proposed, or nil when the deprecated options are removed without one, such as column
    # options that never applied to JSON records.
    def schema
      changes["schema"]
    end

    # Returns [String] the proposal to show to people: where it is, the settings that replace the deprecated options, and
    # what to check before applying them.
    def to_s
      lines = [where]
      lines << "  Cannot translate: #{error}" if error
      unless changes.empty?
        removed = changes.except("schema").map { |name, value| value.nil? ? "#{name}: remove" : "#{name}: #{value.inspect}" }
        lines << "  Set: #{removed.join(', ')}" unless removed.empty?
        lines << "  Set schema: #{schema.inspect}" if schema
      end
      notes.each { |note| lines << "  Check: #{note}" }
      lines.join("\n")
    end

    # Returns [Array<String>] how the first records of the supplied file differ when they are read with this
    # proposal, from how its category reads them now, see RocketJob::Category::Input#preview, such as a key that is
    # missing, or a value or error that changed. Empty when they are the same. Changes nothing.
    #
    # The file is read twice, so supply its file name or IOStreams path, or a stream that responds to #rewind.
    #
    # Raises ArgumentError for a proposal that is not for an input category, or that has no changes.
    def dry_run(stream, limit: 100)
      unless category.is_a?(RocketJob::Category::Input) && changes.any?
        raise(ArgumentError, "Only a proposal that changes an input category can read a file")
      end

      before = read(category, stream, limit)
      after  = read(proposed_category, stream, limit)
      compare(before, after)
    end

    # Returns [RocketJob::Category::Input|RocketJob::Category::Output] a copy of the category with the proposed
    # changes, see #changes.
    def proposed_category
      apply_to(category.deep_dup)
    end

    private

    # Returns [Array|Exception] the records of the file read by the category, or what reading it raised.
    def read(category, stream, limit)
      # A stream, such as a StringIO, is read from its start each time.
      stream.rewind if stream.respond_to?(:rewind)
      category.preview(stream, limit: limit)
    rescue StandardError => e
      e
    end

    def compare(before, after)
      return [] if in_order(before) == in_order(after)
      return [compare_errors(before, after)] if before.is_a?(Exception) || after.is_a?(Exception)

      differences = []
      differences << "Reads #{after.size} records rather than #{before.size}" if before.size != after.size
      before.zip(after).each_with_index do |(old, new), index|
        difference = compare_record(old, new)
        differences << "Record #{index + 1}: #{difference}" if difference
      end
      differences
    end

    # Returns [String] how what the proposal raises differs from what the category raises, or reads, now.
    def compare_errors(before, after)
      return "Now raises #{after.class}: #{after.message}" unless before.is_a?(Exception)
      return "No longer raises #{before.class}: #{before.message}" unless after.is_a?(Exception)
      return "Raises #{after.class} rather than #{before.class}: #{after.message}" unless after.instance_of?(before.class)
      return "Raises #{after.class}, as it does now: #{after.message}" if after.message == before.message

      "Raises #{after.class} with another message: #{after.message}, rather than: #{before.message}"
    end

    def in_order(records)
      return records unless records.is_a?(Array)

      records.map { |record| in_order_record(record) }
    end

    # Hashes are equal whatever the order of their keys, which a record's keys keep.
    def in_order_record(record)
      record.is_a?(Hash) ? record.to_a : record
    end

    def compare_record(old, new)
      return if in_order_record(old) == in_order_record(new)
      return "#{new.inspect} rather than #{old.inspect}" unless old.is_a?(Hash) && new.is_a?(Hash)
      return "keys in another order: #{new.keys.inspect} rather than #{old.keys.inspect}" if old == new

      compare_keys(old, new).join("; ")
    end

    def compare_keys(old, new)
      parts   = []
      missing = old.keys - new.keys
      added   = new.keys - old.keys
      parts << "keys no longer read: #{missing.inspect}" unless missing.empty?
      parts << "new keys: #{added.inspect}" unless added.empty?
      (old.keys & new.keys).each do |key|
        parts << "#{key.inspect} is #{new[key].inspect} rather than #{old[key].inspect}" if old[key] != new[key]
      end
      parts
    end
  end
end

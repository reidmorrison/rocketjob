require "fileutils"
require "uri"

module RocketJob
  module Jobs
    # Job to upload a file into another job.
    #
    # Intended for use by DirmonJob to upload a file into a specified job.
    #
    # Can be used directly for any job class, as long as that job responds
    # to `#upload`.
    class UploadFileJob < RocketJob::Job
      self.priority = 30

      # Name of the job class to instantiate and upload the file into.
      field :job_class_name, type: String, user_editable: true

      # Properties to assign to the job when it is created.
      field :properties, type: Hash, default: {}, user_editable: true

      # Returns [true] since its properties can hold the deprecated category options of the job that it creates, see
      # #schema_proposals.
      def self.proposes_schemas?
        true
      end

      # File to upload
      field :upload_file_name, type: IOStreams::Path, user_editable: true

      # The original Input file name, without any credentials, see RocketJob::DirmonEntry#file_display_name.
      # Used by #upload to extract the IOStreams when present.
      # Shown without any credentials too, see #display_attributes, since a job saved by Rocket Job 7.1, or edited by
      # hand, can hold the url of a file with its user name and password.
      field :original_file_name, type: String, user_editable: true, path: true

      # Optionally set the job id for the downstream job
      # Useful when for example the archived file should contain the job id for the downstream job.
      field :job_id, type: BSON::ObjectId

      validates_presence_of :upload_file_name, :job_class_name
      validate :job_is_a_rocket_job
      validate :job_implements_upload
      validate :file_exists
      validate :job_has_properties

      # Create the job and upload the file into it.
      def perform
        job    = job_class.from_properties(properties)
        job.id = job_id if job_id
        upload_file(job)
        job.save!
      rescue Exception => e
        # Prevent partial uploads
        job&.cleanup! if job.respond_to?(:cleanup!)
        raise(e)
      end

      # Returns [Array<RocketJob::SchemaProposal>] the schemas proposed to replace the deprecated category options in
      # the properties of the job that this job creates, which that job class proposes, see
      # RocketJob::Batch::Categories::ClassMethods#property_schema_proposals. None when its job class is not loaded, or is not a Rocket Job,
      # or when this job has completed or was aborted, since it cannot create its job again. What its job class raises for
      # the properties, such as for a category option that it no longer has, is answered as one proposal with the error,
      # see RocketJob::SchemaProposal.unreadable.
      def schema_proposals
        return [] if completed? || aborted?

        where = "UploadFileJob #{id} (#{state})"
        klass = rocket_job_class
        return [] unless klass && properties.is_a?(Hash)

        proposals = klass.property_schema_proposals(properties, where)
        return proposals.each { |proposal| proposal.owner = self } unless running? && proposals.any?

        # One that is running has created its job already, or is creating it, see RocketJob::SchemaProposal#owner.
        [
          RocketJob::SchemaProposal.new(
            where: where,
            notes: ["It is creating its job from these properties as they are, so they are not changed. Let it " \
                    "finish, then check the job that it created."]
          )
        ]
      rescue StandardError => e
        [RocketJob::SchemaProposal.unreadable(where, e)]
      end

      # Sets the supplied schema proposal, one of #schema_proposals, in the properties of the job that this job creates,
      # as its job class holds them, see RocketJob::Batch::Categories::ClassMethods#properties_with_schema_proposal,
      # and saves them, while this job is in the state that it was read in, since one that started meanwhile has
      # created its job already. With `save` false, only answers the properties that it would save, and changes
      # nothing. See RocketJob::SchemaProposal#apply.
      #
      # Returns [Array<Hash>] the properties before and after, to show, with their paths shown without any credentials,
      # see RocketJob::Plugins::Job::Model::ClassMethods#display_properties.
      #
      # Raises RuntimeError when its state changed, and the properties were not saved.
      def apply_schema_proposal(proposal, save: true)
        before = properties.deep_dup
        after  = rocket_job_class.properties_with_schema_proposal(properties, proposal)
        if save && !rocket_job_save_in_state("properties" => after)
          raise("#{proposal.where}: It is no longer #{state}, so it was not changed. Check it again.")
        end

        [rocket_job_class.display_properties(before), rocket_job_class.display_properties(after)]
      end

      # Returns [Hash] the attributes to show, see RocketJob::Plugins::Job::Model#display_attributes, with the paths
      # in the properties shown without any credentials. The job class decides which of its properties are paths.
      def display_attributes
        attrs = super
        klass = rocket_job_class
        attrs["properties"] = klass.display_properties(attrs["properties"]) if klass && attrs["properties"].is_a?(Hash)
        attrs
      end

      private

      def job_class
        @job_class ||= job_class_name.constantize
      rescue NameError
        nil
      end

      def upload_file(job)
        if job.respond_to?(:upload)
          # Return the database connection for this thread back to the connection pool
          # in case the upload takes a long time and the database connection expires.
          if defined?(ActiveRecord::Base)
            if ActiveRecord::Base.respond_to?(:connection_handler)
              # Rails 7
              ActiveRecord::Base.connection_handler.clear_active_connections!(:all)
            else
              ActiveRecord::Base.connection_pool.release_connection
            end
          end

          if original_file_name
            job.upload(upload_file_name, file_name: original_file_name)
          else
            job.upload(upload_file_name)
          end
        elsif job.respond_to?(:upload_file_name=)
          job.upload_file_name = upload_file_name
        elsif job.respond_to?(:full_file_name=)
          job.full_file_name = upload_file_name
        else
          raise(
            ArgumentError,
            "Model #{job_class_name} must implement '#upload', or have attribute 'upload_file_name' or 'full_file_name'"
          )
        end
      end

      # Returns [Class] the job class when it is defined and is a Rocket Job, otherwise nil, so that it is only asked
      # what a Rocket Job answers, such as #display_attributes.
      def rocket_job_class
        klass = job_class
        klass if klass.is_a?(Class) && klass <= RocketJob::Job
      end

      # Validates job_class is a Rocket Job
      def job_is_a_rocket_job
        klass = job_class
        return if klass.nil? || klass.ancestors&.include?(RocketJob::Job)

        errors.add(:job_class_name, "Model #{job_class_name} must be defined and inherit from RocketJob::Job")
      end

      VALID_INSTANCE_METHODS = %i[upload upload_file_name= full_file_name=].freeze
      private_constant :VALID_INSTANCE_METHODS

      # Validates job_class is a Rocket Job
      def job_implements_upload
        klass = job_class
        return if klass.nil? || klass.instance_methods.intersect?(VALID_INSTANCE_METHODS)

        errors.add(:job_class_name,
                   "#{job_class} must implement any one of: :#{VALID_INSTANCE_METHODS.join(' :')} instance methods")
      end

      def file_exists
        return upload_file_name_url_valid if upload_file_name.is_a?(String)
        # Only check for file existence when it is a local file
        return unless upload_file_name.is_a?(IOStreams::Paths::File)
        return errors.add(:upload_file_name, "Upload file name can't be blank.") if upload_file_name.to_s == ""

        return if upload_file_name.exist?

        errors.add(:upload_file_name, "Upload file: #{upload_file_name.display_name} does not exist.")
      rescue NotImplementedError
        nil
      end

      # A url that IOStreams cannot make a path of is read as stored, a String, see IOStreams::Path.demongoize, so one
      # that is set or changed is checked here, rather than when the job runs, see IOStreams::Path.invalid_url?. A saved
      # one is not, so that a job whose url has a scheme that only the servers that run it register can still be saved
      # elsewhere, such as when it is aborted in a web interface.
      def upload_file_name_url_valid
        return unless new_record? || upload_file_name_changed?
        return unless IOStreams::Path.invalid_url?(upload_file_name)

        errors.add(:upload_file_name, "Upload file: #{RocketJob.path_display_name(upload_file_name)} is not a path or url that IOStreams can read.")
      end

      def job_has_properties
        klass = job_class
        return unless klass

        # Mongoid 9 returns Hash field keys as Strings, earlier versions as Symbols.
        properties.each_pair do |raw_key, value|
          k = raw_key.to_sym
          next if klass.public_method_defined?(:"#{k}=")

          if %i[output_categories input_categories].include?(k)
            category_class = k == :input_categories ? RocketJob::Category::Input : RocketJob::Category::Output
            value.each do |category|
              category.each_pair do |key, _value|
                next if category_class.public_method_defined?(:"#{key}=")

                errors.add(
                  :properties,
                  "Unknown Property in #{k}: Attempted to set a value for #{key}.#{k} which is not allowed on the job #{job_class_name}"
                )
              end
            end
            next
          end

          errors.add(
            :properties,
            "Unknown Property: Attempted to set a value for #{k.inspect} which is not allowed on the job #{job_class_name}"
          )
        end
      end
    end
  end
end

require "active_support/concern"

module RocketJob
  module Batch
    module Categories
      extend ActiveSupport::Concern

      included do
        after_initialize :rocketjob_categories_assign, if: :new_record?
        after_initialize :rocketjob_categories_migrate, unless: :new_record?
        before_perform :rocketjob_categories_input_render
        after_perform :rocketjob_categories_output_render

        # List of categories that this job can load input data into
        embeds_many :input_categories, class_name: "RocketJob::Category::Input"

        # List of categories that this job can save output data into
        embeds_many :output_categories, class_name: "RocketJob::Category::Output"

        # Internal attributes
        class_attribute :defined_input_categories, instance_accessor: false, instance_predicate: false
        class_attribute :defined_output_categories, instance_accessor: false, instance_predicate: false

        # For RJMC to be able to edit jobs
        accepts_nested_attributes_for :input_categories, :output_categories
      end

      # Finds the batch jobs whose categories Rocket Job 5 saved, as a list of their names, which a job converts when it
      # is read, see #rocketjob_categories_migrate, and which Rocket Job 8 cannot read.
      SAVED_BY_V5 = {"input_categories.0" => {"$type" => "symbol"}}.freeze

      module ClassMethods
        # Define a new input category, or replace the input category with the same name, and return it.
        # A subclass that defines a category does not change the categories of its parent class.
        # @see RocketJob::Category::Input
        def input_category(**args)
          RocketJob::Category::Input.warn_deprecated_options(args)
          category                      = RocketJob::Category::Input.new(**args)
          self.defined_input_categories = rocketjob_categories_with(defined_input_categories, category)
          category
        end

        # Define a new output category, or replace the output category with the same name, and return it.
        # A subclass that defines a category does not change the categories of its parent class.
        # @see RocketJob::Category::Output
        def output_category(**args)
          RocketJob::Category::Output.warn_deprecated_options(args)
          category                       = RocketJob::Category::Output.new(**args)
          self.defined_output_categories = rocketjob_categories_with(defined_output_categories, category)
          category
        end

        # Builds this job instance from the supplied properties hash that may contain input and output categories.
        # Keeps the defaults and merges in settings without replacing existing categories.
        def from_properties(properties)
          return super unless properties.key?("input_categories") || properties.key?("output_categories")

          properties        = properties.dup
          input_categories  = properties.delete("input_categories")
          output_categories = properties.delete("output_categories")
          job               = super
          job.merge_input_categories(input_categories)
          job.merge_output_categories(output_categories)
          job
        end

        # Returns [Array<RocketJob::SchemaProposal>] the schemas proposed to replace the deprecated options of the
        # categories that this job class defines, rather than inherits, see RocketJob::Category::Input#schema_proposal.
        # A class holds the same category as its parent class for each one that it inherits, see
        # #rocketjob_categories_with, and a new one for each that it defines or redefines.
        def schema_proposals
          inherited = superclass.respond_to?(:defined_input_categories) ? rocketjob_categories_of(superclass) : []
          rocketjob_categories_of(self).filter_map do |category|
            next if inherited.any? { |parent| parent.equal?(category) }

            category.schema_proposal("#{name}, #{rocketjob_category_label(category)}")
          end
        end

        # Returns [true] since a saved job of this class can hold deprecated category options, see
        # RocketJob::Plugins::Job::Model::ClassMethods#proposes_schemas?.
        def proposes_schemas?
          true
        end

        # Returns [Array<RocketJob::SchemaProposal>] the schemas proposed to replace the deprecated options in the
        # supplied properties of a job of this class, such as those that a Dirmon entry or an UploadFileJob holds, at
        # the supplied place. Each is proposed for the category that the properties build, with the job class's own
        # settings. A category that a job of this class does not start with is named, with or without deprecated
        # options, since #from_properties raises for it, and Rocket Job 8 does not save such properties.
        def property_schema_proposals(properties, where)
          properties = properties.to_h.stringify_keys
          {"input_categories" => RocketJob::Category::Input, "output_categories" => RocketJob::Category::Output}.flat_map do |key, klass|
            Array(properties[key]).filter_map do |category_properties|
              next unless category_properties.is_a?(Hash)

              category_properties = category_properties.stringify_keys
              category            = klass.new(name: (category_properties["name"] || :main).to_sym)
              label               = "#{where}, #{rocketjob_category_label(category)}, in its properties"
              unless rocketjob_defined_category(category)
                next RocketJob::SchemaProposal.new(
                  where: label,
                  error: "#{name} has no #{rocketjob_category_label(category)}, so a job cannot be built from these " \
                         "properties. Remove them, or define that category in the job class."
                )
              end
              next if klass.deprecated_options(category_properties).empty?

              rocketjob_category_from(category, category_properties).schema_proposal(label)
            end
          end
        end

        # Returns [Hash] the supplied properties of a job of this class, such as those that a Dirmon entry or an
        # UploadFileJob holds, with the changes of the supplied schema proposal, one of #property_schema_proposals, set
        # in the properties of the category that it is for. Each deprecated option is set to its default, rather than
        # removed, so that it no longer takes the value that the job class defines, as the proposal reads the files,
        # and a Symbol is stored as a String, since BSON Symbols are not supported. The supplied properties are not
        # changed.
        #
        # Raises ArgumentError when the properties do not name the category of the proposal.
        def properties_with_schema_proposal(properties, proposal)
          key        = proposal.category.is_a?(RocketJob::Category::Input) ? "input_categories" : "output_categories"
          properties = properties.to_h.stringify_keys
          categories = Array(properties[key]).map { |category| category.to_h.stringify_keys }
          index      = categories.index { |category| (category["name"] || :main).to_sym == proposal.category.name }
          raise(ArgumentError, "#{proposal.where}: The properties no longer name this category") unless index

          categories[index] = categories[index].merge(rocketjob_storable(proposal.changes))
          properties.merge(key => categories)
        end

        # Returns [Object] the supplied value with each Symbol in it, as a value or a key, as a String.
        def rocketjob_storable(value)
          case value
          when Hash
            value.to_h { |key, item| [key.is_a?(Symbol) ? key.to_s : key, rocketjob_storable(item)] }
          when Array
            value.map { |item| rocketjob_storable(item) }
          when Symbol
            value.to_s
          else
            value
          end
        end

        # Returns [String] how a category is named in a proposal, such as "input category main".
        def rocketjob_category_label(category)
          "#{category.class.name.demodulize.downcase} category #{category.name}"
        end

        # Returns [RocketJob::Category::Input|RocketJob::Category::Output] the category of the supplied class that a job
        # of this class starts with, by the name of the supplied category, see #rocketjob_categories_assign, or nil when
        # it starts without one.
        def rocketjob_defined_category(category)
          defined = category.is_a?(RocketJob::Category::Input) ? rocketjob_initial_input_categories : defined_output_categories
          defined&.find { |candidate| candidate.name == category.name }
        end

        # Returns [Array<RocketJob::Category::Input>] the input categories that a job of this class starts with: those
        # that it defines, or the main one when it defines none. Copy them before changing them.
        def rocketjob_initial_input_categories
          defined_input_categories || [RocketJob::Category::Input.new]
        end

        # Returns [Hash] the supplied attributes or properties of this job class to show to people, see
        # RocketJob::Plugins::Job::Model.display_properties, with each of its input and output categories also
        # showing its file name without any credentials.
        def display_properties(properties)
          super.to_h do |key, value|
            category_class =
              case key.to_s
              when "input_categories" then RocketJob::Category::Input
              when "output_categories" then RocketJob::Category::Output
              end
            next [key, value] unless category_class && value.is_a?(Array)

            [key, value.map { |category| category.is_a?(Hash) ? category_class.display_properties(category) : category }]
          end
        end

        private

        def rocketjob_categories_of(klass)
          [*klass.defined_input_categories, *klass.defined_output_categories]
        end

        # Returns the category that the supplied properties build for a job of this class, from its own category of
        # the class and name of the supplied one, see #merge_input_categories, without reporting a deprecation warning,
        # or nil when a job of this class has no such category.
        def rocketjob_category_from(category, properties)
          built = rocketjob_defined_category(category)&.deep_dup
          properties.each_pair { |key, value| built.public_send(:"#{key}=", value) } if built
          built
        end

        # Returns [Array] a copy of the supplied categories, which can be nil, with the supplied category in place of
        # the one with the same name, or after them. The supplied categories are not changed, since a class shares
        # them with its subclasses. Only the list is copied, not the categories in it, so that .schema_proposals can
        # tell the categories that a class inherits from those that it defines.
        def rocketjob_categories_with(categories, category)
          categories = categories ? categories.dup : []
          index      = categories.find_index { |cat| cat.name == category.name }
          index ? categories[index] = category : categories << category
          categories
        end
      end

      def input_category(category_name = :main)
        return category_name if category_name.is_a?(Category::Input)
        raise(ArgumentError, "Cannot supply Output Category to input category") if category_name.is_a?(Category::Output)

        # Initialize categories when this method is called before initialization is complete
        rocketjob_categories_assign if input_categories.empty?

        category_name = category_name.to_sym
        # find does not work against this association
        input_categories.each { |category| return category if category.name == category_name }

        raise(
          ArgumentError,
          "Unknown Input Category: #{category_name.inspect}. Registered categories: #{input_categories.collect(&:name).join(',')}"
        )
      end

      def output_category(category_name = :main)
        return category_name if category_name.is_a?(Category::Output)
        raise(ArgumentError, "Cannot supply Input Category to output category") if category_name.is_a?(Category::Input)

        # Initialize categories when this method is called before initialization is complete
        rocketjob_categories_assign if output_categories.empty? && self.class.defined_output_categories

        category_name = category_name.to_sym
        # .find does not work against this association
        output_categories.each { |category| return category if category.name == category_name }

        raise(
          ArgumentError,
          "Unknown Output Category: #{category_name.inspect}. Registered categories: #{output_categories.collect(&:name).join(',')}"
        )
      end

      # Returns [true|false] whether the named category has already been defined
      def input_category?(category_name)
        category_name = category_name.to_sym
        # .find does not work against this association
        input_categories.each { |catg| return true if catg.name == category_name }
        false
      end

      def output_category?(category_name)
        category_name = category_name.to_sym
        # .find does not work against this association
        output_categories.each { |catg| return true if catg.name == category_name }
        false
      end

      # Returns [Array<RocketJob::SchemaProposal>] the schemas proposed to replace the deprecated options of this saved
      # job's categories, see RocketJob::Category::Input#schema_proposal. A job that is running, paused or failed has
      # uploaded its input with them, so it is only told to finish first. None for a job that has completed or was
      # aborted, since it cannot run again. What reading its categories raises is answered as one proposal with the
      # error, see RocketJob::SchemaProposal.unreadable.
      def schema_proposals
        where = "#{self.class.name} #{id} (#{state})"
        return [] if completed? || aborted?

        proposals = (input_categories.to_a + output_categories.to_a).filter_map do |category|
          label = "#{where}, #{self.class.rocketjob_category_label(category)}"
          next category.schema_proposal(label) unless category.is_a?(RocketJob::Category::Input)

          # A job keeps the count of the records that it uploaded, which a scheduled job's next run does not copy.
          defined = self.class.rocketjob_defined_category(category) || RocketJob::Category::Input.new(name: category.name)
          category.schema_proposal(label, defined: defined, uploaded: record_count.to_i.positive?)
        end
        return proposals.each { |proposal| proposal.owner = self } if queued? || proposals.empty?

        note = "It holds deprecated category options, with which it has already uploaded its input. Let it finish, " \
               "or abort it, before upgrading to Rocket Job 8, rather than change it."
        [RocketJob::SchemaProposal.new(where: where, notes: [note])]
      rescue StandardError => e
        [RocketJob::SchemaProposal.unreadable(where, e)]
      end

      # Sets the supplied schema proposal, one of #schema_proposals, in the category of this job that it is for, see
      # RocketJob::SchemaProposal#apply_to, and saves its categories, while the job is still queued, since a worker that
      # started it reads its categories. With `save` false, only answers the category that it would save, and changes
      # nothing. See RocketJob::SchemaProposal#apply.
      #
      # A job whose categories Rocket Job 5 saved, while it is still queued, first saves the categories that reading it
      # converted, see #save_converted_categories!, since saving only those of one kind would leave the others as
      # Rocket Job 5 saved them.
      #
      # Returns [Array<Hash>] the attributes of the category before and after, to show, with its paths shown without
      # any credentials, see Category::Base.display_properties.
      #
      # Raises RuntimeError when it is no longer queued, and the category was not saved.
      def apply_schema_proposal(proposal, save: true)
        input    = proposal.category.is_a?(RocketJob::Category::Input)
        category = input ? input_category(proposal.category.name) : output_category(proposal.category.name)
        before   = category.attributes.except("_id").deep_dup
        after    = proposal.apply_to(category.deep_dup).attributes.except("_id")
        rocketjob_save_category(proposal.where, input ? "input_categories" : "output_categories", category, after) if save
        [category.class.display_properties(before), category.class.display_properties(after)]
      end

      # Returns [Array<Hash>] the categories of this job as Rocket Job 5 saved them, and as reading it converted them,
      # see #rocketjob_categories_migrate, which #save_converted_categories! saves, with their paths shown without any
      # credentials, see RocketJob::Category::Base#display_attributes. When reading it converted none, such as once
      # they are saved, both are its categories as they are.
      def converted_categories
        after = %w[input_categories output_categories].to_h { |key| [key, public_send(key).map(&:display_attributes)] }
        [@rocketjob_categories_saved_by_v5 || after, after]
      end

      # Saves this job, without validating it, when reading it converted the categories that Rocket Job 5 saved, see
      # #rocketjob_categories_migrate, so that Rocket Job 8 can read them. Rocket Job 7 saves them with the next save
      # of the job anyway.
      #
      # Returns [true|false] whether it saved them.
      def save_converted_categories!
        return false unless @rocketjob_categories_saved_by_v5

        save!(validate: false)
        @rocketjob_categories_saved_by_v5 = nil
        true
      end

      # Sets the supplied properties of each input category on it, such as those that a Dirmon entry or an
      # UploadFileJob holds, and reports a deprecation warning for a deprecated option among them, see
      # Category::Base.warn_deprecated_options.
      def merge_input_categories(categories)
        return if categories.blank?

        categories.each do |properties|
          category_name = (properties["name"] || properties[:name] || :main).to_sym
          category      = input_category(category_name)
          rocketjob_categories_merge(category, properties)
        end
      end

      # Sets the supplied properties of each output category on it, see #merge_input_categories.
      def merge_output_categories(categories)
        return if categories.blank?

        categories.each do |properties|
          category_name = (properties["name"] || properties[:name] || :main).to_sym
          category      = output_category(category_name)
          rocketjob_categories_merge(category, properties)
        end
      end

      private

      # Sets the supplied properties on the category, after reporting a deprecation warning for a deprecated option
      # among them, which includes the category's schema, since an input category's columns are not deprecated with one.
      def rocketjob_categories_merge(category, properties)
        category.class.warn_deprecated_options(category.attributes.slice("schema").merge(properties.to_h.stringify_keys))
        properties.each { |key, value| category.public_send(:"#{key}=", value) }
      end

      def rocketjob_categories_assign
        self.input_categories = self.class.rocketjob_initial_input_categories.deep_dup if input_categories.empty?

        return if !output_categories.empty? || !self.class.defined_output_categories

        # Input categories defaults to nil if none was set in the class
        self.output_categories = self.class.defined_output_categories.deep_dup
      end

      # Render the output from the perform.
      def rocketjob_categories_output_render
        return if @rocket_job_output.nil?

        return unless output_categories
        return if output_categories.empty?

        @rocket_job_output = rocketjob_categories_output_render_row(@rocket_job_output)
      end

      # Parse the input data before passing to the perform method
      def rocketjob_categories_input_render
        return if @rocket_job_input.nil?

        @rocket_job_input = rocketjob_categories_input_render_row(@rocket_job_input)
      end

      def rocketjob_categories_input_render_row(row)
        return if row.nil?

        category = input_category
        return row if category.nil?

        category.parse(row)
      end

      def rocketjob_categories_output_render_row(row)
        return if row.nil?

        if row.is_a?(Batch::Result)
          category  = output_category(row.category)
          row.value = category.tabular.render(row.value) if category.tabular?
          return row
        end

        if row.is_a?(Batch::Results)
          results = Batch::Results.new
          row.each { |result| results << rocketjob_categories_output_render_row(result) }
          return results
        end

        category = output_category
        return row unless category.tabular?
        return nil if row.blank?

        category.tabular.render(row)
      end

      # Saves the supplied attributes in place of those of the supplied category of this job, among its categories of
      # the supplied kind, while the job is still in its state, see #apply_schema_proposal.
      def rocketjob_save_category(where, key, category, attributes)
        converted = @rocketjob_categories_saved_by_v5 && rocket_job_saved_in_state? && save_converted_categories!
        documents = public_send(key).map { |item| item.equal?(category) ? item.as_document.merge(attributes) : item.as_document }
        return if rocket_job_save_in_state(key => documents)

        saved = converted ? ", though its categories that Rocket Job 5 saved were saved as Rocket Job 7 converted them" : ""
        raise("#{where}: It is no longer #{state}, so it was not changed#{saved}. Check it again.")
      end

      # Migrate existing v5 batch jobs to v6
      def rocketjob_categories_migrate
        return unless attributes["input_categories"]&.first.is_a?(Symbol)

        # What Rocket Job 5 saved, see #converted_categories.
        @rocketjob_categories_saved_by_v5 = attributes.slice("input_categories", "output_categories").deep_dup

        serializer = :none
        if attribute_present?(:compress)
          serializer = :compress if self[:compress]
          remove_attribute(:compress)
        end

        if attribute_present?(:encrypt)
          serializer = :encrypt if self[:encrypt]
          remove_attribute(:encrypt)
        end

        slice_size = 100
        if attribute_present?(:slice_size)
          slice_size = self[:slice_size].to_i
          remove_attribute(:slice_size)
        end

        main_input_format  = nil
        main_input_mode    = :line
        main_input_columns = nil
        # Only migrate tabular attributes if the job also removed the tabular plugin.
        unless respond_to?(:tabular_input_render)
          if attribute_present?(:tabular_input_format)
            main_input_format = self[:tabular_input_format]
            remove_attribute(:tabular_input_format)
          end

          if attribute_present?(:tabular_input_mode)
            main_input_mode = self[:tabular_input_mode]
            remove_attribute(:tabular_input_mode)
          end

          if attribute_present?(:tabular_input_header)
            main_input_columns = self[:tabular_input_header]
            remove_attribute(:tabular_input_header)
          end
        end

        file_name = nil
        if attribute_present?(:upload_file_name)
          file_name = self[:upload_file_name]
          remove_attribute(:upload_file_name)
        end

        existing                = self[:input_categories]
        self[:input_categories] = []
        self[:input_categories] = existing.collect do |category_name|
          RocketJob::Category::Input.new(
            name:       category_name,
            file_name:  file_name,
            serializer: serializer,
            slice_size: slice_size,
            format:     [:main, "main"].include?(category_name) ? main_input_format : nil,
            columns:    [:main, "main"].include?(category_name) ? main_input_columns : nil,
            mode:       [:main, "main"].include?(category_name) ? main_input_mode : nil
          ).as_document
        end

        collect_output = false
        if attribute_present?(:collect_output)
          collect_output = self[:collect_output]
          remove_attribute(:collect_output)
        end

        collect_nil_output = true
        if attribute_present?(:collect_nil_output)
          collect_nil_output = self[:collect_nil_output]
          remove_attribute(:collect_nil_output)
        end

        main_output_format  = nil
        main_output_columns = nil
        main_output_options = nil

        # Only migrate tabular attributes if the job also removed the tabular plugin.
        unless respond_to?(:tabular_output_render)
          if attribute_present?(:tabular_output_format)
            main_output_format = self[:tabular_output_format]
            remove_attribute(:tabular_output_format)
          end

          if attribute_present?(:tabular_output_header)
            main_output_columns = self[:tabular_output_header]
            remove_attribute(:tabular_output_header)
          end

          if attribute_present?(:tabular_output_options)
            main_output_options = self[:tabular_output_options]
            remove_attribute(:tabular_output_options)
          end
        end

        existing                 = self[:output_categories]
        self[:output_categories] = []
        return unless collect_output

        if existing.blank?
          self[:output_categories] = [
            RocketJob::Category::Output.new(
              nils:           collect_nil_output,
              format:         main_output_format,
              columns:        main_output_columns,
              format_options: main_output_options
            ).as_document
          ]
        elsif existing.first.is_a?(Symbol)
          self[:output_categories] = existing.collect do |category_name|
            RocketJob::Category::Output.new(
              name:           category_name,
              serializer:     serializer,
              nils:           collect_nil_output,
              format:         [:main, "main"].include?(category_name) ? main_output_format : nil,
              columns:        [:main, "main"].include?(category_name) ? main_output_columns : nil,
              format_options: [:main, "main"].include?(category_name) ? main_output_options : nil
            ).as_document
          end
        end
      end
    end
  end
end

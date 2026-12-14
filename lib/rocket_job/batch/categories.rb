require "active_support/concern"

module RocketJob
  module Batch
    module Categories
      extend ActiveSupport::Concern

      # The properties that hold the settings of the job's categories, and the class of each one's categories.
      CATEGORY_PROPERTIES = {
        input_categories:  RocketJob::Category::Input,
        output_categories: RocketJob::Category::Output
      }.freeze

      included do
        after_initialize :rocketjob_categories_assign, if: :new_record?

        # List of categories that this job can load input data into
        embeds_many :input_categories, class_name: "RocketJob::Category::Input"

        # List of categories that this job can save output data into
        embeds_many :output_categories, class_name: "RocketJob::Category::Output"

        # Internal attributes
        class_attribute :defined_input_categories, instance_accessor: false, instance_predicate: false
        class_attribute :defined_output_categories, instance_accessor: false, instance_predicate: false
        class_attribute :rocketjob_input_formats_declared, instance_accessor: false, instance_predicate: false,
                                                           default: [].freeze

        # For RJMC to be able to edit jobs
        accepts_nested_attributes_for :input_categories, :output_categories
      end

      module ClassMethods
        # Define a new input category, or replace the input category with the same name.
        # A subclass that defines a category does not change the categories of its parent class.
        # Raises ArgumentError for an option that Rocket Job v8 removed, see RocketJob::Category::Base.supported_properties.
        # @see RocketJob::Category::Input
        def input_category(**args)
          category                      = RocketJob::Category::Input.new(**RocketJob::Category::Input.supported_properties(args))
          self.defined_input_categories = rocketjob_categories_with(defined_input_categories, category)
          declared                      = rocketjob_input_formats_declared - [category.name]
          self.rocketjob_input_formats_declared = (args.key?(:format) ? declared + [category.name] : declared).freeze
          category
        end

        # Returns [true|false] whether this job class declares the format of the named input category, also as nil, see
        # .input_category, rather than leaving it to the default.
        def input_format_declared?(name = :main)
          rocketjob_input_formats_declared.include?(name.to_sym)
        end

        # Define a new output category, or replace the output category with the same name.
        # A subclass that defines a category does not change the categories of its parent class.
        # Raises ArgumentError for an option that Rocket Job v8 removed, see RocketJob::Category::Base.supported_properties.
        # @see RocketJob::Category::Output
        def output_category(**args)
          category                       = RocketJob::Category::Output.new(**RocketJob::Category::Output.supported_properties(args))
          self.defined_output_categories = rocketjob_categories_with(defined_output_categories, category)
          category
        end

        # Returns [RocketJob::Category::Input] a copy of the named input category that a new job of this class starts
        # with, merged with each of the input categories of the supplied properties of that name, in order, as
        # .from_properties merges them, without building the job, or nil when this class does not define it. An entry
        # that is not a Hash is left to .property_errors, which reports it.
        def rocketjob_input_category_from(properties, name = :main)
          name     = name.to_sym
          category = rocketjob_new_categories(:input_categories).find { |default| default.name == name }
          entries  = properties.to_h.stringify_keys["input_categories"]
          return category unless category && entries.is_a?(Array)

          entries.each do |entry|
            next unless entry.is_a?(Hash) && RocketJob::Category::Input.name_in(entry) == name

            category.merge_properties(entry)
          end
          category
        end

        # Builds this job instance from the supplied properties hash that may contain input and output categories.
        # Keeps the defaults and merges in settings without replacing existing categories.
        # The keys can be Strings or Symbols, since Mongoid 9 returns Hash field keys as Strings, earlier versions as
        # Symbols. Without properties, as nil, it builds a job with the defaults, as a job that is not a batch job does.
        def from_properties(properties)
          properties = properties.to_h.stringify_keys
          return super unless properties.key?("input_categories") || properties.key?("output_categories")

          input_categories  = properties.delete("input_categories")
          output_categories = properties.delete("output_categories")
          job               = super
          job.merge_input_categories(input_categories)
          job.merge_output_categories(output_categories)
          job
        end

        # Returns [Array<String>] why the supplied properties cannot build this job, see
        # RocketJob::Plugins::Job::Model.property_errors, also asking each category of the job whether its properties
        # can be merged into it, see `from_properties`, naming the category in each error, such as
        # "Input category main: Encoding ...". The job is not built.
        def property_errors(properties)
          category_properties = properties.select { |key, _| CATEGORY_PROPERTIES.key?(key.to_sym) }
          errors              = super(properties.except(*category_properties.keys))

          category_properties.each_pair do |key, categories|
            errors.concat(rocketjob_category_property_errors(key.to_sym, categories))
          end
          errors
        end

        # Returns [Hash] the supplied properties of this job class that a Dirmon entry or an UploadFileJob saved before
        # Rocket Job v8, see RocketJob::Plugins::Job::Model.convert_saved_properties, also asking each category that a
        # new job starts with to convert the properties that are merged into it, see `from_properties` and
        # RocketJob::Category::Base#convert_saved_properties. The properties of a category that the job does not
        # define are kept, so that they are reported as not valid, see `property_errors`.
        def convert_saved_properties(properties)
          super.to_h do |key, value|
            category_class = CATEGORY_PROPERTIES[key.to_sym]
            next [key, value] unless category_class && value.is_a?(Array)

            defaults = rocketjob_new_categories(key.to_sym)
            [key, value.map { |category| rocketjob_convert_saved_category(category_class, defaults, category) }]
          end
        end

        # Returns [Array<RocketJob::Category::Input|RocketJob::Category::Output>] new copies of the categories that a
        # new job of this class starts with, for the supplied property, `:input_categories` or `:output_categories`.
        # The input categories are `main` when the class does not define any.
        def rocketjob_new_categories(key)
          if key == :input_categories
            defined_input_categories ? defined_input_categories.deep_dup : [RocketJob::Category::Input.new]
          else
            defined_output_categories ? defined_output_categories.deep_dup : []
          end
        end

        # Returns [Hash] the supplied attributes or properties of this job class to show to people, see
        # RocketJob::Plugins::Job::Model.display_properties, with each of its input and output categories also
        # showing its file name without any credentials.
        def display_properties(properties)
          super.to_h do |key, value|
            category_class = CATEGORY_PROPERTIES[key.to_sym]
            next [key, value] unless category_class && value.is_a?(Array)

            [key, value.map { |category| category.is_a?(Hash) ? category_class.display_properties(category) : category }]
          end
        end

        private

        # Returns [Array] a copy of the supplied categories, which can be nil, with the supplied category in place of
        # the one with the same name, or after them. The supplied categories are not changed, since a class shares
        # them with its subclasses.
        def rocketjob_categories_with(categories, category)
          categories = categories ? categories.dup : []
          index      = categories.find_index { |cat| cat.name == category.name }
          index ? categories[index] = category : categories << category
          categories
        end

        # Returns [Hash] the supplied properties of a category, see `convert_saved_properties`, converted by the one of
        # the supplied categories, that a new job starts with, that they are merged into, when there is one.
        def rocketjob_convert_saved_category(category_class, defaults, properties)
          return properties unless properties.is_a?(Hash)

          name     = category_class.name_in(properties)
          category = defaults.find { |default| default.name == name }
          category ? category.convert_saved_properties(properties) : properties
        end

        # Returns [Array<String>] why the supplied list of the properties of each category cannot be merged into the
        # categories that a new job starts with, see `from_properties`, such as a category that it does not define.
        def rocketjob_category_property_errors(key, categories)
          unless categories.is_a?(Array) && categories.all?(Hash)
            return ["#{key} must be a list of the properties of each category, such as " \
                    "[{\"name\" => \"main\", \"encoding\" => \"Windows-1252\"}]"]
          end

          category_class = CATEGORY_PROPERTIES[key]
          direction      = category_class.name.demodulize
          defaults       = rocketjob_new_categories(key)
          categories.flat_map do |properties|
            name     = category_class.name_in(properties)
            category = defaults.find { |default| default.name == name }
            unless category
              next ["#{direction} category #{name}: Not defined by the job #{self.name}, which defines: " \
                    "#{defaults.empty? ? 'none' : defaults.collect(&:name).join(', ')}"]
            end

            category.property_errors(properties).map { |message| "#{direction} category #{name}: #{message}" }
          end
        end
      end

      def input_category(category_name = :main)
        return category_name if category_name.is_a?(Category::Input)
        raise(ArgumentError, "Cannot supply Output Category to input category") if category_name.is_a?(Category::Output)

        # Initialize categories when this method is called before initialization is complete
        rocketjob_categories_assign if input_categories.empty?

        rocketjob_category_named(input_categories, category_name) ||
          raise(
            ArgumentError,
            "Unknown Input Category: #{category_name.to_sym.inspect}. Registered categories: #{input_categories.collect(&:name).join(',')}"
          )
      end

      def output_category(category_name = :main)
        return category_name if category_name.is_a?(Category::Output)
        raise(ArgumentError, "Cannot supply Input Category to output category") if category_name.is_a?(Category::Input)

        # Initialize categories when this method is called before initialization is complete
        rocketjob_categories_assign if output_categories.empty? && self.class.defined_output_categories

        rocketjob_category_named(output_categories, category_name) ||
          raise(
            ArgumentError,
            "Unknown Output Category: #{category_name.to_sym.inspect}. Registered categories: #{output_categories.collect(&:name).join(',')}"
          )
      end

      # Returns [true|false] whether the named category has already been defined
      def input_category?(category_name)
        !rocketjob_category_named(input_categories, category_name).nil?
      end

      def output_category?(category_name)
        !rocketjob_category_named(output_categories, category_name).nil?
      end

      def merge_input_categories(categories)
        return if categories.blank?

        categories.each do |properties|
          input_category(RocketJob::Category::Input.name_in(properties)).merge_properties(properties)
        end
      end

      def merge_output_categories(categories)
        return if categories.blank?

        categories.each do |properties|
          output_category(RocketJob::Category::Output.name_in(properties)).merge_properties(properties)
        end
      end

      private

      # Keeps the input and output categories of this job, with their settings, such as `slice_size`, when it restarts,
      # see RocketJob::Plugins::Job::Persistence#create_restart!. Each category decides what it copies, see
      # RocketJob::Category::Base#restart_copy, an input category from the category of its name that this job class
      # defines, see RocketJob::Category::Input#restart_copy.
      def rocket_job_restart_copy_to(job)
        super
        defined               = self.class.rocketjob_new_categories(:input_categories)
        job.input_categories  = input_categories.collect do |category|
          category.restart_copy(defined.find { |default| default.name == category.name })
        end
        job.output_categories = output_categories.collect(&:restart_copy)
      end

      # Returns [RocketJob::Category::Input|RocketJob::Category::Output] the category with the supplied name, or nil.
      def rocketjob_category_named(categories, category_name)
        category_name = category_name.to_sym
        # .find does not work against this association
        categories.each { |category| return category if category.name == category_name }
        nil
      end

      def rocketjob_categories_assign
        self.input_categories = self.class.rocketjob_new_categories(:input_categories) if input_categories.empty?
        return unless output_categories.empty?

        categories             = self.class.rocketjob_new_categories(:output_categories)
        self.output_categories = categories unless categories.empty?
      end
    end
  end
end

module RocketJob
  class ThrottleDefinitions
    attr_accessor :throttles

    def initialize
      @throttles = []
    end

    def add(method_name, filter, description = nil)
      unless filter.is_a?(Symbol) || filter.is_a?(Proc)
        raise(ArgumentError, "Filter for #{method_name} must be a Symbol or Proc")
      end
      raise(ArgumentError, "Cannot define #{method_name} twice, undefine previous throttle first") if exist?(method_name)

      @throttles += [ThrottleDefinition.new(method_name, filter, description)]
    end

    # Undefine a previously defined throttle
    def remove(method_name)
      throttles.delete_if { |throttle| throttle.method_name == method_name }
    end

    # Has a throttle been defined?
    def exist?(method_name)
      throttles.any? { |throttle| throttle.method_name == method_name }
    end

    # Returns [ThrottleDefinition] the first throttle that was triggered,
    # or nil if no throttles were triggered.
    #
    # The returned definition exposes both the filter (`extract_filter`) and the
    # human readable reason (`extract_description`) so callers can apply the filter
    # and persist why the job was throttled.
    def matching_throttle(job, *args)
      throttles.find { |throttle| throttle.throttled?(job, *args) }
    end

    # Returns [Array(ThrottleDefinition, Object)] the first throttle that was triggered, see #matching_throttle, and the
    # filter that it returns, see ThrottleDefinition#extract_filter, so that a worker can apply the filter and persist
    # why the job was throttled, or nil when no throttle was triggered.
    #
    # Also nil when the filter of the first throttle that was triggered is nil or false, as it was in Rocket Job 6: such
    # a throttle throttles nothing, and the throttles after it are not checked.
    def matching_throttle_and_filter(job, *)
      throttle = matching_throttle(job, *)
      return unless throttle

      filter = throttle.extract_filter(job, *)
      [throttle, filter] if filter
    end

    # Returns the matching filter, see #matching_throttle_and_filter,
    # or nil if no throttles were triggered.
    def matching_filter(job, *)
      matching_throttle_and_filter(job, *)&.last
    end

    def deep_dup
      new_defination           = dup
      new_defination.throttles = throttles.map(&:dup)
      new_defination
    end
  end
end

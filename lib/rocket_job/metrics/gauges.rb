module RocketJob
  module Metrics
    # Reports, once in each interval, the gauges that a subclass reads with #read: each series, by its name, unit and
    # dimensions, and 0 once for a series that had a value at the previous reading but has none now, rather than
    # nothing, so that a chart shows it drop to 0 rather than end at its last value.
    class Gauges
      def initialize
        @previous = {}
      end

      # Reports the current readings to `metrics`, as Semantic Logger's observe_metrics yields it.
      def report(metrics, **)
        readings = read(**)
        @previous.each_key { |series| readings[series] = 0 unless readings.key?(series) }
        readings.each do |(name, unit, dimensions), value|
          metrics.gauge(name, value, unit: unit, dimensions: dimensions)
        end
        @previous = readings.reject { |_series, value| value.zero? }
      end

      private

      # Returns [Hash<Array(String, String, Hash), Numeric>] the value of each series, by its name, unit and dimensions.
      def read
        raise NotImplementedError
      end
    end
  end
end

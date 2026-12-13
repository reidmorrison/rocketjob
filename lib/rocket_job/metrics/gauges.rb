module RocketJob
  module Metrics
    # Reports, once in each interval, the gauges that a subclass reads with #read: each series, by its name, unit and
    # dimensions, and 0 once for a series that had a value at the previous report but has none now, rather than
    # nothing, so that a chart shows it drop to 0 rather than end at its last value.
    #
    # It reads them on a thread of its own, rather than as it reports them, since Semantic Logger calls every observer
    # of the process one after another on its collection thread: a slow read, such as an aggregation over a large
    # jobs collection, would otherwise hold up the collection, and so the export, of every metric of the process.
    # Each report gives the readings of the read that the previous report started, if it has finished, and starts the
    # next read. So the gauges are still read once in each interval, and only while a metric appender collects
    # the metrics, but their readings are one interval old, or older after a read that took longer than the interval,
    # and nothing is reported until the first read finishes.
    #
    # A read that raises reports nothing, rather than the counts of an earlier read, which may no longer be true, and
    # so does a read still under way at the next report, which starts no other read until it finishes. The readings
    # of each read are reported once. A series that had a value at the report before such a gap, but has none once a
    # read succeeds again, is reported as 0 then.
    #
    # It logs the first of a run of reads that raise, and the first report that skips a read, but not the rest, as
    # Semantic Logger does for an observer that raises or is slow, so that a read that keeps failing, or is slow at
    # every report, does not fill the log.
    #
    # It knows the readings of its last read, the series that it last reported with a value, its reading thread and
    # whether that read is under way, and whether it has logged a failed read or a skipped one.
    class Gauges
      include SemanticLogger::Loggable

      def initialize
        # Guards the readings, the series last reported, the reading thread, whether its read is under way, and
        # whether a skipped read was logged, which two threads use.
        @lock      = Mutex.new
        # Held for the whole of a read, so that only one is under way at a time. Also guards whether the last read
        # failed, which only a read uses.
        @reading   = Mutex.new
        @readings  = nil
        @previous  = {}
        @thread    = nil
        @under_way = false
        @failing   = false
        @skipped   = false
      end

      # Reports to `metrics`, as Semantic Logger's observe_metrics yields it, the readings of the read that finished
      # since the previous report, if it succeeded, then starts the next read on a thread of its own, unless the last
      # one is still under way. Called on Semantic Logger's collection thread, which it never holds up with a read.
      def report(metrics)
        @lock.synchronize do
          readings  = @readings
          @readings = nil
          report_readings(metrics, readings) if readings
          start_reading
        end
      end

      # Reads the gauges on the calling thread, and keeps the readings for the next #report. The reading thread calls
      # it, and so can a test, to read them when it chooses. It never reads while another thread does: it waits for
      # that read to finish first, and the readings kept are those of the read that finished last.
      #
      # When reading raises, it keeps no readings, so that the next report reports none, and logs the exception
      # unless the read before it raised too.
      #
      # Returns [true|false] whether it read them.
      def refresh(**)
        @reading.synchronize do
          keep(read(**))
          @failing = false
          true
        rescue StandardError, ScriptError => e
          keep(nil)
          unless @failing
            @failing = true
            logger.error("Failed to read the gauges: none are reported, and no further failure is logged, until a " \
                         "read succeeds", e)
          end
          false
        end
      end

      private

      # Returns [Hash<Array(String, String, Hash), Numeric>] the value of each series, by its name, unit and dimensions.
      def read
        raise NotImplementedError
      end

      # Keeps the readings of a read for the next report, nil for none. On the reading thread, that ends the read that
      # the report started, under the same lock, so that a report never finds a read under way that has already kept
      # its readings. Not on another thread, such as a call to #refresh that read before the reading thread did, which
      # still has its read to make.
      def keep(readings)
        @lock.synchronize do
          @readings  = readings
          @under_way = false if Thread.current.equal?(@thread)
        end
      end

      # Reports each series of the readings, and 0 for each one that had a value at the previous report but has none
      # now, then keeps those with a value.
      def report_readings(metrics, readings)
        @previous.each_key { |series| readings[series] = 0 unless readings.key?(series) }
        readings.each do |(name, unit, dimensions), value|
          metrics.gauge(name, value, unit: unit, dimensions: dimensions)
        end
        @previous = readings.reject { |_series, value| value.zero? }
      end

      # Starts the next read on a thread of its own, unless the last one is still under way, which it warns of the
      # first time.
      def start_reading
        return skip_reading if reading_under_way?

        @thread      = Thread.new { refresh }
        # Named here, rather than by the thread, so that it has its name before this returns.
        @thread.name = thread_name
        # Only once the thread started, so that a thread that could not be started does not stop every later read.
        # The thread cannot end its read before this, since this holds the lock that keeping its readings takes.
        @under_way   = true
      end

      # Returns [true|false] whether the read that a report started has not kept its readings yet. Not once its
      # thread has ended, such as by an exception that the read does not rescue, so that the next report still
      # starts a read.
      def reading_under_way?
        @under_way && @thread.alive?
      end

      # Logs the first report that skips a read, and no other.
      def skip_reading
        return if @skipped

        @skipped = true
        logger.warn("Skipped reading the gauges, since the previous read is still under way. Further skipped reads " \
                    "are not logged.")
      end

      # Returns [String] the name of its reading thread, after its class, such as "rocketjob job counts".
      def thread_name
        "rocketjob #{self.class.name.to_s.demodulize.underscore.tr('_', ' ')}"
      end
    end
  end
end

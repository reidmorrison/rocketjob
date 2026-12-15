require_relative "test_helper"

class ThrottleDefinitionsTest < Minitest::Test
  describe RocketJob::ThrottleDefinitions do
    describe "#matching_throttle_and_filter" do
      # Exceeds its throttles, and returns the filter of the first one, as its attributes say.
      let(:job_class) do
        Struct.new(:exceed_first, :first_filter, :exceed_second, keyword_init: true) do
          def logger
            SemanticLogger["ThrottleDefinitionsTest"]
          end

          def first_exceeded?
            exceed_first
          end

          def second_exceeded?
            exceed_second
          end

          def second_filter
            {second: true}
          end
        end
      end

      let(:throttles) do
        throttles = RocketJob::ThrottleDefinitions.new
        throttles.add(:first_exceeded?, :first_filter)
        throttles.add(:second_exceeded?, :second_filter)
        throttles
      end

      it "returns the first throttle that was triggered, and its filter" do
        job              = job_class.new(exceed_first: true, first_filter: {first: true}, exceed_second: true)
        throttle, filter = throttles.matching_throttle_and_filter(job)

        assert_equal :first_exceeded?, throttle.method_name
        assert_equal({first: true}, filter)
        assert_equal({first: true}, throttles.matching_filter(job))
      end

      it "checks the throttles after one that was not triggered" do
        job              = job_class.new(exceed_first: false, exceed_second: true)
        throttle, filter = throttles.matching_throttle_and_filter(job)

        assert_equal :second_exceeded?, throttle.method_name
        assert_equal({second: true}, filter)
      end

      it "returns nil when no throttle was triggered" do
        job = job_class.new(exceed_first: false, exceed_second: false)

        assert_nil throttles.matching_throttle_and_filter(job)
        assert_nil throttles.matching_filter(job)
      end

      [nil, false].each do |value|
        it "returns nil once the filter of the first throttle that was triggered is #{value.inspect}, without checking the throttles after it" do
          job = job_class.new(exceed_first: true, first_filter: value, exceed_second: true)

          assert_nil throttles.matching_throttle_and_filter(job)
          assert_nil throttles.matching_filter(job)
        end
      end
    end
  end
end

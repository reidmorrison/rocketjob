require_relative "test_helper"

class ThrottleDefinitionsTest < Minitest::Test
  describe RocketJob::ThrottleDefinitions do
    let(:definitions) do
      definitions = RocketJob::ThrottleDefinitions.new
      definitions.add(:first_exceeded?, :throttle_filter_class)
      definitions
    end

    describe "#with" do
      it "returns a copy with the throttle added after the others" do
        copy = definitions.with(:second_exceeded?, :throttle_filter_id, "Second")

        assert_equal %i[first_exceeded? second_exceeded?], copy.throttles.collect(&:method_name)
        assert_equal "Second", copy.throttles.last.description
      end

      it "does not change the throttles that it is called on" do
        definitions.with(:second_exceeded?, :throttle_filter_id)

        assert_equal %i[first_exceeded?], definitions.throttles.collect(&:method_name)
      end

      it "rejects a throttle that is already defined" do
        assert_raises(ArgumentError) { definitions.with(:first_exceeded?, :throttle_filter_class) }
      end
    end

    describe "#without" do
      it "returns a copy without the throttle" do
        assert_empty definitions.without(:first_exceeded?).throttles
      end

      it "does not change the throttles that it is called on" do
        definitions.without(:first_exceeded?)

        assert definitions.exist?(:first_exceeded?)
      end
    end

    describe "#remove" do
      it "does not change a copy made with dup" do
        copy = definitions.dup
        copy.remove(:first_exceeded?)

        assert definitions.exist?(:first_exceeded?)
        refute copy.exist?(:first_exceeded?)
      end
    end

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
        RocketJob::ThrottleDefinitions.new.
          with(:first_exceeded?, :first_filter).
          with(:second_exceeded?, :second_filter)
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

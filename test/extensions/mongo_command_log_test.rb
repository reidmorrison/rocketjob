require_relative "../test_helper"

class MongoCommandLogTest < Minitest::Test
  describe Mongo::Monitoring::CommandLogSubscriber do
    # Rails Semantic Logger 6 logs a structured entry for each command of a subscriber whose logger is
    # Mongo::Logger.logger, in place of the driver's lines.
    it "is left as the driver defines it, logging through the driver's logger" do
      subscriber = Mongo::Monitoring::CommandLogSubscriber.new

      assert_same Mongo::Logger.logger, subscriber.send(:logger)
      %i[started succeeded failed].each do |method|
        file, = Mongo::Monitoring::CommandLogSubscriber.instance_method(method).source_location

        assert file.end_with?("mongo/monitoring/command_log_subscriber.rb"), "#{method} is defined in #{file}"
      end
    end
  end
end

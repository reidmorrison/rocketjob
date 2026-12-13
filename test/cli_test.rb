require_relative "test_helper"

class CLITest < Minitest::Test
  describe RocketJob::CLI do
    describe ".rails_semantic_logger_gem" do
      it "names Rails Semantic Logger without a version for Semantic Logger 5" do
        assert_equal "gem 'rails_semantic_logger'", RocketJob::CLI.rails_semantic_logger_gem("5.4.0")
      end

      it "names the version of Rails Semantic Logger 6 for Semantic Logger 6, which Bundler would not choose" do
        assert_equal "gem 'rails_semantic_logger', '~> 6.0.0.beta1'", RocketJob::CLI.rails_semantic_logger_gem("6.0.0.beta1")
        assert_equal "gem 'rails_semantic_logger', '~> 6.0.0.beta1'", RocketJob::CLI.rails_semantic_logger_gem("6.0.0")
      end

      it "names the one for the Semantic Logger that is loaded" do
        expected = SemanticLogger::VERSION.start_with?("5.") ? "gem 'rails_semantic_logger'" : "gem 'rails_semantic_logger', '~> 6.0.0.beta1'"

        assert_equal expected, RocketJob::CLI.rails_semantic_logger_gem
      end
    end
  end
end

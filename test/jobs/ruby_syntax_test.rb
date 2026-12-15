require_relative "../test_helper"
require "rocket_job/jobs/ruby_syntax"

module Jobs
  class RubySyntaxTest < Minitest::Test
    describe RocketJob::Jobs::RubySyntax do
      describe ".error" do
        it "returns nil for code without a syntax error" do
          assert_nil RocketJob::Jobs::RubySyntax.error("x = 1\nx", before: "def perform\n", after: "\nend")
        end

        it "counts the lines of the code from its first line, after the text before it" do
          error = RocketJob::Jobs::RubySyntax.error("x = 1\nputs(x,,2)", before: "def perform\n", after: "\nend")

          assert_match(/\Asyntax error, unexpected ','.* \(line 2\)\z/, error)
        end

        it "names the error as the code alone has it when the error is in the text after the code" do
          error = RocketJob::Jobs::RubySyntax.error("x = 1\nx = [", before: "def perform\n", after: "\nend")

          assert_match(/\Asyntax error, unexpected end-of-(input|file)\b.* \(line 2\)\z/, error)
        end

        it "names the last line of the code for an error in the text after it that the code alone does not have" do
          assert_equal "syntax error, unexpected 'end' (line 2)", RocketJob::Jobs::RubySyntax.error("x = 1\nx", after: "\nend")
        end
      end
    end
  end
end

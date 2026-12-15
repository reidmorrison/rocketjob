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

        it "names the error as the code has it without the text after it when the error is in that text" do
          error = RocketJob::Jobs::RubySyntax.error("x = 1\nif x", before: "def perform\n", after: "\nend")

          assert_match(/\Asyntax error, unexpected end-of-(input|file)\b.* \(line 2\)\z/, error)
        end

        it "names the last line of the code for an error in the text after it that the code does not have without it" do
          # Ruby 3.3 quotes the token as `end'.
          assert_match(/\Asyntax error, unexpected [`']end' \(line 2\)\z/, RocketJob::Jobs::RubySyntax.error("x = 1\nx", after: "\nend"))
        end

        it "names the line of an error that Ruby reports once the method around the code ends, such as for a break" do
          error = RocketJob::Jobs::RubySyntax.error("break\nx = 1", before: "def perform\n", after: "\nend")

          assert_match(/\AInvalid break.* \(line 1\)\z/, error)
        end

        it "names the error as the code has it after the text before it, which the job reads it after" do
          error = RocketJob::Jobs::RubySyntax.error("z = row /2\nif z", before: "def perform(row)\n", after: "\nend")

          assert_match(/\Asyntax error, unexpected end-of-(input|file)\b.* \(line 2\)\z/, error)
        end
      end
    end
  end
end

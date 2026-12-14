require "ripper"

module RocketJob
  module Jobs
    # Finds the syntax error in Ruby code without running it, as Ripper parses it, on MRI and on JRuby, so that an
    # OnDemandJob or an OnDemandBatchJob can validate its code: loading the code to find out would run any code that
    # ends the method it is loaded into, such as `end; File.delete(name); def again`.
    class RubySyntax < Ripper
      # Returns [String] the first syntax error in the supplied Ruby code, with its line, or nil when it has none.
      #
      # Parameters:
      #   code [String]
      #   line [Integer] the number of its first line, such as 0 for code that starts with a line that a job adds,
      #     such as `def perform`, so that the lines are counted from the first line that the user wrote.
      def self.error(code, line: 1)
        syntax = new(code, "(code)", line)
        syntax.parse
        syntax.error if syntax.error?
      end

      # Returns [String] the first syntax error found, or a message of its own when Ripper gave none.
      def error
        @error || "syntax error"
      end

      private

      # Ripper calls these with the message of a syntax error, followed by the code in error for some.
      %i[on_parse_error compile_error on_alias_error on_assign_error on_class_name_error on_param_error].each do |event|
        define_method(event) do |message, *|
          @error ||= "#{message} (line #{lineno})"
        end
      end
    end
  end
end

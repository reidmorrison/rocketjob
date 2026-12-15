require "ripper"

module RocketJob
  module Jobs
    # Finds the syntax error in Ruby code without running it, on MRI and on JRuby, so that an OnDemandJob or an
    # OnDemandBatchJob can validate its code: loading the code to find out would run any code that ends the method it
    # is loaded into, such as `end; File.delete(name); def again`.
    #
    # Ripper parses the code first, since its messages name each error. Code that it accepts is then compiled, without
    # running it, see #compile, since some errors are only found then, such as a `break`, `next` or `retry` outside of
    # a block or a rescue, which JRuby's Ripper does not report. JRuby reports a few errors only once the code runs,
    # such as a `redo` outside of a block, or a `yield` outside of a method: on JRuby, code with one of them is valid,
    # and fails when the job runs it.
    class RubySyntax < Ripper
      # The exceptions that JRuby's Ripper raises for code that it fails to read, rather than report its error, see
      # .error. None on MRI.
      RIPPER_FAILURES = (defined?(JRUBY_VERSION) ? [Java::JavaLang::RuntimeException] : []).freeze

      # Ripper's messages for a `break`, `next` or `redo` outside of a block, which MRI's Ripper reports once the method
      # that holds it ends, on the line of its `end`, rather than on its own line, as it does outside of a method, see
      # .error.
      LATE_ERRORS = /\AInvalid (break|next|redo)\z/
      private_constant :RIPPER_FAILURES, :LATE_ERRORS

      # Returns [String] the first syntax error in the supplied Ruby code, with its line in the code, counted from its
      # first line, or nil when it has none.
      #
      # Checks the code as a job runs it, between the supplied text before and after it, such as `def perform` and
      # `end` around code that is the body of the method #perform. An error after the code, in the text after it, is
      # the error of the code itself, so it is given on a line of the code, see .error_in_code, as is one on the blank
      # lines that end the code, such as at the end of unfinished code. An error that MRI's Ripper reports once the
      # method that holds it ends, see LATE_ERRORS, is given on the line that compiling the code names for it, where
      # Prism finds it, when it is a line of the code that is not after the one that Ripper named, since Prism names
      # the line of the first error that it found, which can be another one, when the code has more than one. MRI 3.3
      # compiles with parse.y rather than Prism, which for code that ends the method itself, such as
      # `x = 1\nbreak\nend`, finds the `end` too many in the text after the code first, so there the error stays on the
      # line that Ripper named, that of the `end` in the code.
      #
      # Parameters:
      #   code [String]
      #   before [String] the text before the code, ending with a newline, such as "def perform\n".
      #   after [String] the text after the code, starting with a newline, such as "\nend".
      def self.error(code, before: "", after: "")
        source        = before + code + after
        first_line    = 1 - before.count("\n")
        message, line = first_error_of(source, first_line)
        if message&.match?(LATE_ERRORS)
          compiled = compiled_line(source, first_line)
          line     = compiled if compiled&.between?(1, [line, code.lines.count].min)
        end
        last_line     = [code.rstrip.lines.count, 1].max
        message, line = error_in_code(message, code, last_line, before: before) if line && line > last_line
        line ? "#{message} (line #{line})" : message
      end

      # Returns [Array(String, Integer)] the supplied error, which Ripper reported after the supplied last line of the
      # code that is not blank, such as in the text after the code, see .error, on a line of the code, at most that
      # one:
      # - As the code has it without the text after it, still after the text before it, as the job reads it, naming
      #   what the code lacks, rather than the text that the code never shows, such as for code whose last line is
      #   unfinished, which leaves the `end` after it to close what it opened.
      # - Or on the last line of the code, when it has no error without that text, such as code with an `end` too many,
      #   which closes the method before the `end` after it.
      def self.error_in_code(message, code, last_line, before:)
        without_after, without_after_line = first_error_of(before + code, 1 - before.count("\n"))
        without_after_line ? [without_after, [without_after_line, last_line].min] : [message, last_line]
      end
      private_class_method :error_in_code

      # Returns [Integer] the line of the first syntax error that compiling the supplied code finds, see
      # #compiled_error, or nil when it finds none, or names no line, or Ripper fails to read the code.
      #
      # Parameters:
      #   code [String]
      #   line [Integer] the number of its first line.
      def self.compiled_line(code, line)
        syntax = new(code, "(code)", line)
        # Reads the encoding that a magic comment names, which the code is compiled in, see #source_to_compile.
        syntax.parse
        syntax.compiled_error&.last
      rescue ArgumentError, *RIPPER_FAILURES
        nil
      end
      private_class_method :compiled_line

      # Returns [Array(String, Integer)] the first syntax error in the supplied code, and its line, which is nil for an
      # error that names none, or nil when the code has none, see #first_error.
      #
      # Parameters:
      #   code [String]
      #   line [Integer] the number of its first line.
      def self.first_error_of(code, line)
        syntax = new(code, "(code)", line)
        syntax.parse
      rescue ArgumentError => e
        # MRI's Ripper raises, without naming the line, for code that Ruby cannot read, such as code whose magic
        # comment names an encoding that Ruby does not know, `# encoding: foo`, for which Ruby raises as well once it
        # runs the code, where JRuby's Ripper reports it as a syntax error.
        [e.message.lines.first.to_s.strip, nil]
      rescue *RIPPER_FAILURES
        # JRuby's Ripper raises a Java exception for some code, rather than report its syntax error: such as
        # java.lang.ArrayIndexOutOfBoundsException for code whose last line is `=begin`, without a newline after it, an
        # embedded document without its `=end`, which a newline leaves without one, so the code is read again ending with
        # a newline, which reports that error. First, since JRuby's compiler raises it for that code too. Otherwise the
        # code is compiled, which finds the error, such as that of `?\x` or `@ = 1`, for which it raises
        # java.lang.ClassCastException or java.lang.NullPointerException, also when the code is valid once it ends with
        # a newline, which can change what code means: a backslash at its end is an error, which a newline turns into
        # the continuation of its last line. JRuby's compiler can name a line after that of the error, such as the line
        # after `?\x`, as it does when it runs the code.
        (first_error_of("#{code}\n", line) unless code.end_with?("\n")) || syntax.compiled_error
      else
        syntax.first_error
      end
      private_class_method :first_error_of

      # Parameters, see Ripper.new:
      #   code [String]
      #   file_name [String]
      #   line [Integer] the number of its first line.
      def initialize(code, file_name = "(ripper)", line = 1)
        super
        @code = code
        @line = line
      end

      # Returns [Array(String, Integer)] the first syntax error in the code, once it has been parsed, see Ripper#parse,
      # and its line: as Ripper reports it, or a message of its own when Ripper gave none, otherwise as compiling the
      # code reports it, see #compile; or nil when it has none. The line is nil when the error names none.
      def first_error
        return [@message || "syntax error", @message_line] if error?

        compiled_error
      end

      # Returns [Array(String, Integer)] the first syntax error that compiling the code finds, see #compile, and its
      # line, which is nil for an error that names none, or nil when it has none, without parsing it first, such as for
      # code that Ripper fails to read, see .first_error_of. On JRuby, compiling code whose last line is `=begin`, without
      # a newline after it, raises java.lang.ArrayIndexOutOfBoundsException, as its Ripper does.
      def compiled_error
        compile
        nil
      rescue SyntaxError => e
        compile_failure(e)
      end

      private

      # Ripper calls these with the message of a syntax error, followed by the code in error for some.
      %i[on_parse_error compile_error on_alias_error on_assign_error on_class_name_error on_param_error].each do |event|
        define_method(event) do |message, *|
          return if @message

          @message      = message
          @message_line = lineno
        end
      end

      # Compiled before the code, on a line of its own, see #compile.
      THROW_BEFORE_RUNNING = "BEGIN { throw :compiled }\n".freeze

      # The byte order mark that code can start with, see #source_to_compile.
      BYTE_ORDER_MARK = "\xEF\xBB\xBF".b.freeze
      private_constant :THROW_BEFORE_RUNNING, :BYTE_ORDER_MARK

      # Compiles the code with `instance_eval`, as the jobs run it, without running it: Ruby compiles all of the code
      # before it runs any of it, raising SyntaxError for an error in any of it, but for the few that JRuby reports only
      # once the code runs, and then runs the BEGIN block added before it first, before the code and any BEGIN block of
      # its own, which throws, so that none of the code runs, see #source_to_compile.
      #
      # In a method without local variables, as the jobs run the code, since the code sees those of the method that
      # evaluates it, and would read a name that is one of them as that variable, rather than as a method.
      def compile
        catch(:compiled) { Object.new.instance_eval(source_to_compile, filename, @line - 1) }
      end

      # Returns [String] the code after the BEGIN block that #compile adds, in the encoding that Ripper read the code
      # in, such as the one that a magic comment on its first line names, `# encoding: ascii-8bit`, as the jobs run it,
      # since Ruby reads a magic comment only on the first line, or on the second after a `#!` line, and the BEGIN block
      # moves it down one line.
      #
      # Without the byte order mark that the code starts with, if any, which Ruby skips only at the start of the code,
      # and which Ripper read the encoding after, as Ruby does.
      def source_to_compile
        (THROW_BEFORE_RUNNING + @code.b.delete_prefix(BYTE_ORDER_MARK)).force_encoding(encoding)
      end

      # Returns [Array(String, Integer)] the error that the supplied SyntaxError names, and its line, as Ripper's errors
      # are given: from the first line of its message, which names the line, since the lines after it, such as those of
      # the code around the error that Prism shows, would also show the BEGIN block that #compile adds. The line is nil
      # when that first line does not name one.
      def compile_failure(exception)
        first         = exception.message.lines.first.to_s.strip
        line, message = first.match(/\A#{Regexp.escape(filename)}:(-?\d+): (.+)\z/)&.captures
        line ? [message, line.to_i] : [first, nil]
      end
    end
  end
end

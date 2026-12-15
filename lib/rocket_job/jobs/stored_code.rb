require "rocket_job/jobs/ruby_syntax"

module RocketJob
  module Jobs
    # Gives the Ruby code that a job keeps in its fields, such as the code of an OnDemandJob, as the server runs it once
    # MongoDB returns it: in UTF-8, since MongoDB stores every String in UTF-8. Checks that such code can run, which
    # the job then runs itself.
    module StoredCode
      BYTE_ORDER_MARK = "\uFEFF".freeze
      private_constant :BYTE_ORDER_MARK

      private

      # Returns [String] the supplied code as the job runs it: in UTF-8, without a byte order mark that starts it, which
      # Ruby skips at the start of the code that it reads, but not once the job puts the code in a method.
      #
      # Raises EncodingError for code that cannot be converted to UTF-8, which MongoDB cannot store either.
      def code_to_run(code)
        code.to_s.encode(Encoding::UTF_8).delete_prefix(BYTE_ORDER_MARK)
      end

      # Adds an error to the supplied field when the code that the block returns, see #code_to_run, cannot run: when it
      # cannot be converted to UTF-8, or is not valid UTF-8, even only in a comment, which Ruby skips, since MongoDB
      # cannot store it, or when it has a syntax error. Checks the syntax without running the code, see RubySyntax,
      # since validating the job must not run code that ends a method that it is loaded into, which loading it would.
      # The block builds the code within the rescue, since building it converts the code.
      #
      # Parameters:
      #   field [Symbol]
      #   before [String] the text that the job runs before the code, such as `def perform` and a newline for code that
      #     is the body of a method, see RubySyntax.error.
      #   after [String] the text that the job runs after the code, such as a newline and `end`.
      def validate_code_to_run(field, before: "", after: "")
        code  = yield
        error = code.valid_encoding? ? RubySyntax.error(code, before: before, after: after) : "invalid byte sequence in UTF-8"
        errors.add(field, "Failed to parse :#{field}, #{error}") if error
      rescue EncodingError => e
        errors.add(field, "Failed to parse :#{field}, #{e.message}")
      end
    end
  end
end

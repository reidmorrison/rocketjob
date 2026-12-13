module RocketJob
  module Upgrade
    # Something in the database to change before upgrading to Rocket Job 8, other than a deprecated category option,
    # which RocketJob::SchemaProposal proposes, see RocketJob::Upgrade.findings.
    class Finding
      # Returns [String] where it is, such as "ImportJob 5f1c... (paused)".
      attr_reader :where

      # Returns [Array<String>] what Rocket Job 8 does with it, and what to change.
      attr_reader :notes

      def initialize(where:, notes:)
        @where = where
        @notes = notes
      end

      # Returns [String] the finding to show to people, as RocketJob::SchemaProposal#to_s shows a proposal.
      def to_s
        [where, *notes.map { |note| "  Check: #{note}" }].join("\n")
      end
    end
  end
end

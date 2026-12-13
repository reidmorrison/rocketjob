module RocketJob
  module Upgrade
    # Something in the database to change before upgrading to Rocket Job 8, other than a deprecated category option,
    # which RocketJob::SchemaProposal proposes, see RocketJob::Upgrade.findings.
    class Finding
      # Returns [String] where it is, such as "ImportJob 5f1c... (paused)".
      attr_reader :where

      # Returns [Array<String>] what Rocket Job 8 does with it, and what to change.
      attr_reader :notes

      # Returns [BSON::ObjectId|nil] the id of the saved document that it is about, such as to apply only the changes of
      # one job, see RocketJob::Upgrade.apply.
      attr_reader :owner_id

      # The block, when supplied, makes the change, see #apply: it is given whether to save it, and returns what the
      # document held before and after.
      def initialize(where:, notes:, owner_id: nil, &change)
        @where    = where
        @notes    = notes
        @owner_id = owner_id
        @change   = change
      end

      # Returns [Array<String>] what to check before making the change, see #apply, as RocketJob::Upgrade.apply shows it:
      # none, since #notes say what the change is.
      def checks
        []
      end

      # Returns [true|false] whether #apply can make the change, rather than a person, see #notes.
      def applicable?
        !@change.nil?
      end

      # Makes the change, which is saved unless `save` is false, so that it can be shown without making it.
      #
      # Returns [Array<Hash>] what the document held before and after.
      #
      # Raises ArgumentError when the change is for a person to make, see #applicable?.
      def apply(save: true)
        raise(ArgumentError, "#{where}: Change it by hand") unless applicable?

        @change.call(save)
      end

      # Returns [String] the finding to show to people, as RocketJob::SchemaProposal#to_s shows a proposal.
      def to_s
        [where, *notes.map { |note| "  Check: #{note}" }].join("\n")
      end
    end
  end
end

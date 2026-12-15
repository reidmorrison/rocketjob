# Job to dynamically perform ruby code on demand,
#
# Create or schedule a generalized job for one off fixes or cleanups.
#
# Example: Iterate over all rows in a table:
#   code = <<~CODE
#     User.unscoped.all.order('updated_at DESC').each do |user|
#       user.cleanse_attributes!
#       user.save!
#     end
#   CODE
#
#   RocketJob::Jobs::OnDemandJob.create!(
#     code:          code,
#     description:   'Cleanse users'
#   )
#
# Example: Test job in a console:
#   code = <<~CODE
#     User.unscoped.all.order('updated_at DESC').each do |user|
#       user.cleanse_attributes!
#       user.save!
#     end
#   CODE
#
#   job = RocketJob::Jobs::OnDemandJob.new(code: code, description: 'cleanse users')
#   job.perform_now
#
# Example: Pass input data:
#   code = <<~CODE
#     puts data['a'] * data['b']
#   CODE
#
#   RocketJob::Jobs::OnDemandJob.create!(
#     code: code,
#     data: {'a' => 10, 'b' => 2}
#   )
#
# Example: Retain output:
#   code = <<~CODE
#     data['result'] = data['a'] * data['b']
#   CODE
#
#   RocketJob::Jobs::OnDemandJob.create!(
#     code:           code,
#     data:           {'a' => 10, 'b' => 2}
#   )
#
# Example: Schedule the job to run nightly at 2am Eastern:
#
#   RocketJob::Jobs::OnDemandJob.create!(
#     cron_schedule: '0 2 * * * America/New_York',
#     code:          code
#   )
#
# Example: Change the job priority, description, etc.
#
#   RocketJob::Jobs::OnDemandJob.create!(
#     code:          code,
#     description:   'Cleanse users',
#     priority:      30
#   )
#
# Example: Automatically retry up to 5 times on failure:
#
#   RocketJob::Jobs::OnDemandJob.create!(
#     retry_limit: 5,
#     code:        code
#   )
require "rocket_job/jobs/stored_code"

module RocketJob
  module Jobs
    class OnDemandJob < RocketJob::Job
      include RocketJob::Plugins::Cron
      include RocketJob::Plugins::Retry
      include StoredCode

      self.description         = "On Demand Job"
      self.destroy_on_complete = false
      self.retry_limit         = 0

      # Be sure to store key names only as Strings, not Symbols
      field :data, type: Hash, default: {}, user_editable: true, copy_on_restart: true
      field :code, type: String, user_editable: true, copy_on_restart: true

      validates :code, presence: true
      validate :validate_code

      before_perform :load_code

      # The text before and after the code in the method #perform that #load_code defines, see #perform_source.
      PERFORM_START = "def perform\n".freeze
      PERFORM_END   = "\nend".freeze
      private_constant :PERFORM_START, :PERFORM_END

      private

      def load_code
        instance_eval(perform_source, __FILE__, __LINE__)
      end

      # Returns [String] the source of the method #perform that #load_code defines: the code as its body, as the job
      # runs it, see StoredCode#code_to_run.
      def perform_source
        "#{PERFORM_START}#{code_to_run(code)}#{PERFORM_END}"
      end

      # Checks the code as the job runs it, as the body of #perform, see StoredCode#validate_code_to_run.
      def validate_code
        validate_code_to_run(:code, before: PERFORM_START, after: PERFORM_END) { code_to_run(code) }
      end

      # Allow multiple instances of this job to run with the same cron schedule
      def rocket_job_cron_singleton_check
      end
    end
  end
end

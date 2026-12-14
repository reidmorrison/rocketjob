require_relative "../../test_helper"

module Plugins
  module Job
    class ModelTest < Minitest::Test
      class SimpleJob < RocketJob::Job
        def perform
          10
        end
      end

      class PathJob < RocketJob::Job
        field :url, type: String, path: true
        field :file_name, type: IOStreams::Path
        field :note, type: String

        def perform
        end
      end

      class TwoArgumentJob < RocketJob::Job
        self.priority = 53

        def perform(left, right)
          left + right
        end
      end

      describe RocketJob::Plugins::Job::Model do
        after do
          RocketJob::Job.destroy_all
        end

        describe ".underscore_name" do
          it "derives the name from the class, dropping the Job suffix" do
            assert_equal "plugins/job/model_test/simple", SimpleJob.underscore_name
          end

          it "can be overridden" do
            SimpleJob.underscore_name = "custom_name"

            assert_equal "custom_name", SimpleJob.underscore_name
          ensure
            SimpleJob.instance_variable_set(:@underscore_name, nil)
          end
        end

        describe ".human_name" do
          it "derives a human readable name" do
            assert_equal "Plugins/Job/Model Test/Simple", SimpleJob.human_name
          end

          it "can be overridden" do
            SimpleJob.human_name = "Custom Human"

            assert_equal "Custom Human", SimpleJob.human_name
          ensure
            SimpleJob.instance_variable_set(:@human_name, nil)
          end
        end

        describe ".collective_name" do
          it "derives a pluralized underscored name" do
            assert_equal "plugins/job/model_test/simples", SimpleJob.collective_name
          end

          it "can be overridden" do
            SimpleJob.collective_name = "customs"

            assert_equal "customs", SimpleJob.collective_name
          ensure
            SimpleJob.instance_variable_set(:@collective_name, nil)
          end
        end

        describe "#seconds and #duration" do
          it "measures time in the queue when not yet started" do
            job = SimpleJob.new(created_at: 10.seconds.ago)

            assert_operator job.seconds, :>=, 10
            assert_kind_of String, job.duration
          end

          it "measures elapsed run time while running" do
            job = SimpleJob.new(started_at: 5.seconds.ago)

            assert_operator job.seconds, :>=, 5
          end

          it "measures total run time once completed" do
            job = SimpleJob.new(started_at: 20.seconds.ago, completed_at: 5.seconds.ago)

            assert_in_delta 15, job.seconds, 1
          end
        end

        describe "#expired?" do
          it "is false when there is no expiry" do
            refute_predicate SimpleJob.new, :expired?
          end

          it "is true once the expiry has passed" do
            assert_predicate SimpleJob.new(expires_at: 1.minute.ago), :expired?
          end

          it "is false when the expiry is in the future" do
            refute_predicate SimpleJob.new(expires_at: 1.minute.from_now), :expired?
          end
        end

        describe "#sleeping? #worker_count #worker_names" do
          it "reports no workers for a queued job" do
            job = SimpleJob.new

            assert_equal 0, job.worker_count
            assert_empty job.worker_names
          end

          it "reports a worker for a running, assigned job" do
            job = SimpleJob.new(worker_name: "server:1")
            job.start

            assert_equal 1, job.worker_count
            assert_equal ["server:1"], job.worker_names
            refute_predicate job, :sleeping?
          end

          it "is sleeping when running without an assigned worker" do
            job = SimpleJob.new
            job.start

            assert_predicate job, :sleeping?
          end
        end

        describe "#run_now!" do
          it "clears run_at so the job runs immediately" do
            job = SimpleJob.create!(run_at: 1.day.from_now)
            job.run_now!

            assert_nil job.reload.run_at
          end

          it "does nothing when run_at is already nil" do
            job = SimpleJob.create!
            job.run_now!

            assert_nil job.reload.run_at
          end
        end

        describe "#scheduled_at" do
          it "returns run_at when set" do
            at  = 1.day.from_now
            job = SimpleJob.new(run_at: at)

            assert_equal at.to_i, job.scheduled_at.to_i
          end

          it "falls back to created_at" do
            job = SimpleJob.create!

            assert_equal job.created_at, job.scheduled_at
          end
        end

        describe "#worker_on_server?" do
          it "is false when no worker is assigned" do
            refute SimpleJob.new.worker_on_server?("server:1")
          end

          it "matches the server name prefix of the worker name" do
            job = SimpleJob.new(worker_name: "server:1:2")

            assert job.worker_on_server?("server:1")
            refute job.worker_on_server?("other")
          end

          it "does not match a server whose name starts with the same characters" do
            job = SimpleJob.new(worker_name: "server:12:3")

            refute job.worker_on_server?("server:1")
          end
        end

        describe ".field" do
          it "defines a field without options" do
            job_class = Class.new(RocketJob::Job) { field :notes }

            assert_equal "Hello", job_class.new(notes: "Hello").notes
          end

          it "defines fields that share their options" do
            options   = {type: String, default: "Hello", class_attribute: true, user_editable: true, copy_on_restart: true}
            job_class = Class.new(RocketJob::Job) do
              field :first_note, options
              field :second_note, options
            end
            job_class.second_note = "Changed"

            assert_equal "Hello", job_class.new.first_note
            assert_equal "Changed", job_class.new.second_note
            assert_equal %i[first_note second_note], job_class.user_editable_fields.last(2)
            assert_equal %i[first_note second_note], job_class.rocket_job_restart_attributes.last(2)
          end

          it "defines a field with frozen options" do
            options   = {type: String, class_attribute: true}.freeze
            job_class = Class.new(RocketJob::Job) { field :note, options }
            job_class.note = "Hello"

            assert_equal "Hello", job_class.new.note
          end

          it "evaluates the Proc default of a class attribute in each job" do
            job_class = Class.new(RocketJob::Job) do
              field :report_date, type: Date, default: -> { Date.today }, class_attribute: true
              field :label, type: String, default: -> { "Priority #{priority}" }, class_attribute: true
            end

            assert_equal Date.today, job_class.new.report_date
            assert_equal "Priority 50", job_class.new.label
            assert_equal "Priority 7", job_class.new(priority: 7).label

            job_class.label = -> { "Changed" }

            assert_equal "Changed", job_class.new.label
          end
        end

        describe ".path_fields" do
          it "includes fields declared as paths, and fields of type IOStreams::Path" do
            assert_equal %i[url file_name], PathJob.path_fields
          end

          it "is empty without any paths" do
            assert_empty SimpleJob.path_fields
          end
        end

        describe "#display_attributes" do
          it "shows paths without their credentials" do
            job = PathJob.new(
              url:       "sftp://user:secret@sftp.example.org/in/file.csv",
              file_name: "sftp://user:secret@sftp.example.org/in/other.csv",
              note:      "sftp://user:secret@not.a.path"
            )
            attrs = job.display_attributes

            assert_equal "sftp://sftp.example.org/in/file.csv", attrs["url"]
            assert_equal "sftp://sftp.example.org/in/other.csv", attrs["file_name"]
            assert_equal "sftp://user:secret@not.a.path", attrs["note"]
            assert_equal "sftp://user:secret@sftp.example.org/in/file.csv", job.url
          end

          it "leaves out paths that are not set" do
            refute PathJob.new.display_attributes.key?("url")
          end
        end

        describe ".display_properties" do
          it "shows the paths of the job class without their credentials" do
            properties = PathJob.display_properties(url: "sftp://user:secret@sftp.example.org/in/file.csv", note: "sftp://user:secret@h")

            assert_equal({url: "sftp://sftp.example.org/in/file.csv", note: "sftp://user:secret@h"}, properties)
          end
        end

        describe "#as_json" do
          it "takes the options of to_json" do
            job  = SimpleJob.new(description: "Hello")
            json = JSON.parse(job.to_json(only: %w[state description]))

            assert_equal "queued", json["state"]
            assert_equal "Hello", json["description"]
            refute json.key?("priority")
            assert json.key?("seconds")
            assert json.key?("duration")
          end

          it "returns the methods that it is given, with its own" do
            json = SimpleJob.new.as_json(methods: [:worker_count])

            assert_equal 0, json["worker_count"]
            assert json.key?("seconds")
            assert json.key?("duration")
          end
        end

        describe "#status" do
          it "stringifies times and ids for a queued job" do
            job    = SimpleJob.create!
            status = job.status

            assert_equal :queued, status["state"]
            # The BSON::ObjectId and Time values are converted to Strings.
            assert_kind_of String, status["_id"]
            assert_kind_of String, status["created_at"]
          end
        end

        describe "#scheduled?" do
          it "returns true if job is queued to run in the future" do
            job = SimpleJob.new(run_at: 1.day.from_now)

            assert_predicate job, :queued?
            assert_predicate job, :scheduled?
            job.start

            assert_predicate job, :running?
            refute_predicate job, :scheduled?
          end

          it "returns false if job is queued and can be run now" do
            job = SimpleJob.new

            assert_predicate job, :queued?
            refute_predicate job, :scheduled?
          end

          it "returns false if job is running" do
            job = SimpleJob.new
            job.start

            assert_predicate job, :running?
            refute_predicate job, :scheduled?
          end
        end

        describe "with queued jobs" do
          before do
            RocketJob::Job.delete_all
            SimpleJob.create!(description: "first")
            SimpleJob.create!(description: "second", run_at: 1.day.from_now)
            SimpleJob.create!(description: "third", run_at: 2.days.from_now)
          end

          describe "#scheduled" do
            it "returns only scheduled jobs" do
              count = 0
              RocketJob::Job.scheduled.each do |job|
                count += 1

                assert_predicate job, :scheduled?
              end
              assert_equal 2, count
            end
          end

          describe "#queued_now" do
            it "returns only queued jobs, not scheduled ones" do
              count = 0
              RocketJob::Job.queued_now.each do |job|
                count += 1

                refute_predicate job, :scheduled?, -> { job.ai }
              end
              assert_equal 1, count
            end
          end

          describe "#queued" do
            it "returns all queued jobs" do
              count = 0
              RocketJob::Job.queued.each do |_job|
                count += 1
              end

              assert_equal 3, count
            end
          end
        end
      end
    end
  end
end

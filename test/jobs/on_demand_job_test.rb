require_relative "../test_helper"

module Jobs
  class OnDemandJobTest < Minitest::Test
    describe RocketJob::Jobs::OnDemandJob do
      before do
        RocketJob::Jobs::OnDemandJob.delete_all
      end

      describe "#valid?" do
        it "does not run the code, which can end the method that it is loaded into" do
          Dir.mktmpdir do |dir|
            file_name = File.join(dir, "ran.txt")
            job       = RocketJob::Jobs::OnDemandJob.new(code: "end\nFile.write(#{file_name.inspect}, 'ran')\ndef again")

            assert_predicate job, :valid?
            refute_path_exists file_name
          end
        end

        it "names the syntax error in the code and its line" do
          job = RocketJob::Jobs::OnDemandJob.new(code: "x = 1\nputs(x,,2)\nx")

          refute_predicate job, :valid?
          assert_equal 1, job.errors[:code].size
          assert_match(/\AFailed to parse :code, syntax error, unexpected ','.* \(line 2\)\z/, job.errors[:code].first)
        end
      end

      describe "#perform" do
        it "hello world" do
          code = <<~CODE
            logger.info 'Hello World'
          CODE

          job = RocketJob::Jobs::OnDemandJob.new(code: code)
          job.perform_now
        end

        it "retain output" do
          code = <<~CODE
            data["result"] = "h" * 24
          CODE

          job = RocketJob::Jobs::OnDemandJob.new(code: code)
          job.perform_now

          assert_equal "h" * 24, job.data["result"]
        end

        it "accepts input data" do
          code = <<~CODE
            data["result"] = data["a"] * data["b"]
          CODE

          job = RocketJob::Jobs::OnDemandJob.new(
            code: code,
            data: {"a" => 10, "b" => 2}
          )
          job.perform_now

          assert_equal 20, job.data["result"]
        end

        it "validates code" do
          code = <<~CODE
            def bad code
          CODE

          job = RocketJob::Jobs::OnDemandJob.new(code: code)

          refute_predicate job, :valid?
          assert_raises ::Mongoid::Errors::Validations do
            job.perform_now
          end
        end
      end
    end
  end
end

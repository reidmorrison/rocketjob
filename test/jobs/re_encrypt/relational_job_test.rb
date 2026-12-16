require_relative "../../test_helper"
require "active_record"
require "timeout"

ActiveRecord::Base.configurations = YAML.safe_load(ERB.new(File.read("test/config/database.yml")).result)
ActiveRecord::Base.establish_connection(:test)

ActiveRecord::Schema.define version: 0 do
  create_table :relational_job_users, force: true do |t|
    t.string :encrypted_name
    t.string :encrypted_email
  end

  create_table :relational_job_empties, force: true do |t|
    t.string :encrypted_name
  end
end

module Jobs
  module ReEncrypt
    class RelationalJobTest < Minitest::Test
      # Keeps the range of ids that #perform receives, to check them.
      class RangesJob < RocketJob::Jobs::ReEncrypt::RelationalJob
        input_category slice_size: 2

        output_category

        def perform(range)
          super
          [range.first_id, range.last_id]
        end
      end

      # Changes the row with the value `three` after the job read it, and before the job writes it back, as the
      # application can while the job runs.
      class ApplicationWritesJob < RocketJob::Jobs::ReEncrypt::RelationalJob
        private

        def re_encrypt(encrypted_value)
          if SymmetricEncryption.decrypt(encrypted_value) == "three"
            changed = SymmetricEncryption.encrypt("changed", random_iv: true)
            self.class.connection.execute("update relational_job_users set encrypted_name = '#{changed}' where id = 3")
          end
          super
        end
      end

      describe RocketJob::Jobs::ReEncrypt::RelationalJob do
        include SemanticLogger::Test::Minitest

        let(:connection) { ActiveRecord::Base.connection }
        let(:names) { %w[one two three four five] }

        before do
          # The encrypted columns of each table are found once, and kept, so that a table created after they were read
          # would be missing: find them again.
          [RocketJob::Jobs::ReEncrypt::RelationalJob, RangesJob, ApplicationWritesJob].each(&:reset_encrypted_columns)
          RangesJob.delete_all
          ApplicationWritesJob.delete_all
          connection.execute("delete from relational_job_users")
          names.each_with_index do |name, index|
            encrypted = SymmetricEncryption.encrypt(name, random_iv: true)
            connection.execute("insert into relational_job_users (id, encrypted_name) values (#{index + 1}, '#{encrypted}')")
          end
        end

        it "re-encrypts every row, one range of ids per slice, highest ids first" do
          before = connection.select_rows("select encrypted_name from relational_job_users order by id").flatten
          job    = RangesJob.create!(table_name: "relational_job_users")
          job.perform_now

          assert_predicate job, :completed?, -> { job.input.failed.first&.exception&.message }
          assert_equal 5, job.record_count
          assert_equal [[4, 5], [2, 3], [1, 1]], job.output.flat_map(&:to_a)

          values = connection.select_rows("select encrypted_name from relational_job_users order by id").flatten

          # Encrypted again with the current key, each with a new random IV, as each value was encrypted with one.
          assert_equal(names, values.map { |value| SymmetricEncryption.decrypt(value) })
          values.zip(before).each { |value, old_value| refute_equal old_value, value }
        ensure
          job&.cleanup!
        end

        it "keeps the random IV and the compression of each value" do
          compressed = SymmetricEncryption.encrypt("two", random_iv: true, compress: true)
          connection.execute("update relational_job_users set encrypted_name = '#{compressed}' where id = 2")
          fixed_iv = SymmetricEncryption.encrypt("four")
          connection.execute("update relational_job_users set encrypted_name = '#{fixed_iv}' where id = 4")

          job = RangesJob.create!(table_name: "relational_job_users")
          job.perform_now

          assert_predicate job, :completed?, -> { job.input.failed.first&.exception&.message }
          values  = connection.select_rows("select encrypted_name from relational_job_users order by id").flatten
          headers = values.map { |value| SymmetricEncryption.header(value) }

          assert_equal(names, values.map { |value| SymmetricEncryption.decrypt(value) })
          # Only the value encrypted without a random IV is the one that the cipher returns for it without one again,
          # so that it can still be queried.
          random_ivs = values.zip(names, headers).map do |value, name, header|
            SymmetricEncryption.encrypt(name, random_iv: false, compress: header.compressed?) != value
          end

          assert_equal [true, true, true, false, true], random_ivs
          assert_equal [false, true, false, false, false], headers.map(&:compressed?)
        ensure
          job&.cleanup!
        end

        it "keeps a value that an authenticated cipher encrypted without a random IV, whose header holds its IV, queryable" do
          cipher            = SymmetricEncryption.cipher
          secondary_ciphers = SymmetricEncryption.secondary_ciphers
          begin
            # Rotated from an aes-128-cbc key to an aes-256-gcm key, and then to the next, keeping the earlier keys to
            # read what they encrypted.
            cbc_key = SymmetricEncryption::Cipher.new(cipher_name: "aes-128-cbc", key: "1" * 16, iv: "1" * 16, version: 2)
            old_key = SymmetricEncryption::Cipher.new(cipher_name: "aes-256-gcm", key: "2" * 32, iv: "2" * 12, version: 3)
            new_key = SymmetricEncryption::Cipher.new(cipher_name: "aes-256-gcm", key: "3" * 32, iv: "3" * 12, version: 4)

            SymmetricEncryption.cipher = cbc_key
            unauthenticated = SymmetricEncryption.encrypt("one", random_iv: false)
            connection.execute("update relational_job_users set encrypted_name = '#{unauthenticated}' where id = 1")
            unauthenticated_random_iv = SymmetricEncryption.encrypt("three", random_iv: true)
            connection.execute(
              "update relational_job_users set encrypted_name = '#{unauthenticated_random_iv}' where id = 3"
            )

            SymmetricEncryption.cipher = old_key
            compressed = SymmetricEncryption.encrypt("two", random_iv: false, compress: true)
            connection.execute("update relational_job_users set encrypted_name = '#{compressed}' where id = 2")
            fixed_iv = SymmetricEncryption.encrypt("four", random_iv: false)
            connection.execute("update relational_job_users set encrypted_name = '#{fixed_iv}' where id = 4")
            random_iv = SymmetricEncryption.encrypt("five", random_iv: true)
            connection.execute("update relational_job_users set encrypted_name = '#{random_iv}' where id = 5")

            SymmetricEncryption.cipher            = new_key
            SymmetricEncryption.secondary_ciphers = [old_key, cbc_key, cipher]

            job = RangesJob.create!(table_name: "relational_job_users")
            job.perform_now

            assert_predicate job, :completed?, -> { job.input.failed.first&.exception&.message }
            values = connection.select_rows("select encrypted_name from relational_job_users order by id").flatten

            assert_equal(names, values.map { |value| SymmetricEncryption.decrypt(value) })
            assert_equal([4, 4, 4, 4, 4], values.map { |value| SymmetricEncryption.header(value).version })
            # Those encrypted without a random IV as the new key encrypts them without one, which is what a query looks
            # for, and the others with a random IV.
            assert_equal SymmetricEncryption.encrypt("one", random_iv: false), values[0]
            assert_equal SymmetricEncryption.encrypt("two", random_iv: false, compress: true), values[1]
            refute_equal SymmetricEncryption.encrypt("three", random_iv: false), values[2]
            assert_equal SymmetricEncryption.encrypt("four", random_iv: false), values[3]
            refute_equal SymmetricEncryption.encrypt("five", random_iv: false), values[4]
          ensure
            job&.cleanup!
            SymmetricEncryption.cipher            = cipher
            SymmetricEncryption.secondary_ciphers = secondary_ciphers
          end
        end

        describe ".encrypted_columns" do
          it "finds the encrypted columns of each table" do
            columns = RangesJob.encrypted_columns

            assert_equal %w[encrypted_name encrypted_email], columns["relational_job_users"]
            assert_equal ["encrypted_name"], columns["relational_job_empties"]
            refute_includes columns.keys, "users"
          end

          it "finds them again after finding them raised an exception" do
            down = -> { raise ActiveRecord::ConnectionNotEstablished, "database is down" }
            RangesJob.stub(:connection, down) do
              2.times do
                assert_raises(ActiveRecord::ConnectionNotEstablished) { RangesJob.encrypted_columns }
              end
            end

            assert_equal %w[encrypted_name encrypted_email], RangesJob.encrypted_columns["relational_job_users"]
          end

          it "finds them again after finding them was interrupted" do
            slow = -> { sleep 5 }

            RangesJob.stub(:connection, slow) do
              assert_raises(Timeout::Error) do
                Timeout.timeout(0.01) { RangesJob.encrypted_columns }
              end
            end

            assert_equal %w[encrypted_name encrypted_email], RangesJob.encrypted_columns["relational_job_users"]
          end

          it "finds them with the connection of each job class" do
            column     = Struct.new(:name)
            connection = Object.new
            connection.define_singleton_method(:tables) { ["secrets"] }
            connection.define_singleton_method(:columns) { |_table| [column.new("id"), column.new("encrypted_ssn")] }

            assert_includes RocketJob::Jobs::ReEncrypt::RelationalJob.encrypted_columns.keys, "relational_job_users"
            RangesJob.stub(:connection, connection) do
              assert_equal({"secrets" => ["encrypted_ssn"]}, RangesJob.encrypted_columns)
            end
          end

          it "finds a column added after they were found, once they are reset" do
            refute_includes RangesJob.encrypted_columns.keys, "relational_job_added"

            connection.create_table(:relational_job_added, force: true) { |t| t.string :encrypted_code }

            refute_includes RangesJob.encrypted_columns.keys, "relational_job_added"
            RangesJob.reset_encrypted_columns

            assert_equal ["encrypted_code"], RangesJob.encrypted_columns["relational_job_added"]
          ensure
            connection.drop_table(:relational_job_added, if_exists: true)
          end
        end

        it "keeps a value that the application wrote after the job read its row" do
          job    = ApplicationWritesJob.create!(table_name: "relational_job_users")
          events = semantic_logger_events { job.perform_now }

          assert_predicate job, :completed?, -> { job.input.failed.first&.exception&.message }
          values = connection.select_rows("select encrypted_name from relational_job_users order by id").flatten
          names  = values.map { |value| SymmetricEncryption.decrypt(value) }

          assert_equal %w[one two changed four five], names
          assert(events.any? { |event| event.message.include?("relational_job_users") && event.message.include?("3") },
                 -> { events.map(&:message).inspect })
        ensure
          job&.cleanup!
        end

        it "encrypts the other values of a row again, though the application wrote one of them after the job read it" do
          emails = {2 => "two@example.org", 3 => "three@example.org"}.transform_values do |email|
            SymmetricEncryption.encrypt(email, random_iv: true)
          end
          emails.each_pair do |id, email|
            connection.execute("update relational_job_users set encrypted_email = '#{email}' where id = #{id}")
          end

          job    = ApplicationWritesJob.create!(table_name: "relational_job_users")
          events = semantic_logger_events { job.perform_now }

          assert_predicate job, :completed?, -> { job.input.failed.first&.exception&.message }
          rows = connection.select_rows("select encrypted_name, encrypted_email from relational_job_users where id in (2, 3) order by id")

          assert_equal([%w[two two@example.org], %w[changed three@example.org]],
                       rows.map { |row| row.map { |value| SymmetricEncryption.decrypt(value) } })
          rows.zip(emails.values).each do |(_name, email), old_email|
            refute_equal old_email, email, "Must encrypt each email again, with a new random IV"
          end
          warnings = events.select { |event| event.level == :warn }.map(&:message)

          assert_equal 1, warnings.size, -> { warnings.inspect }
          assert_includes warnings.first, "encrypted_name"
        ensure
          job&.cleanup!
        end

        it "uploads nothing for an empty table" do
          job = RangesJob.create!(table_name: "relational_job_empties")
          job.perform_now

          assert_predicate job, :completed?
          assert_equal 0, job.record_count
        ensure
          job&.cleanup!
        end
      end
    end
  end
end

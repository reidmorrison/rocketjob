# Batch Worker to Re-encrypt all encrypted fields in MySQL that start with `encrytped_`.
#
# Run in Rails console:
#   RocketJob::Jobs::ReEncrypt::RelationalJob.start
#
# Notes:
# * Uses table names directly since models can be removed over time and the data still needs to be re-encrypted.
# * This job will find any column in the database that starts with`encrypted_`.
# * This means that temporary or other tables not part of the application tables will also be processed.
# * Since it automatically finds and re-encrypts any column, new columns are handled without any manual intervention.
if defined?(ActiveRecord)
  require "active_record"
  require "concurrent"

  module RocketJob
    module Jobs
      module ReEncrypt
        class RelationalJob < RocketJob::Job
          include RocketJob::Batch

          self.priority                 = 30
          self.destroy_on_complete      = false
          self.throttle_running_jobs    = 1
          self.throttle_running_workers = 10

          input_category slice_size: 1_000
          input_contract RocketJob::Batch::RangeContract

          # Name of the table being re-encrypted
          field :table_name, type: String

          # Limit the number of records to re-encrypt in test environments
          field :limit, type: Integer

          validates_presence_of :table_name
          before_batch :upload_records

          # Returns [Hash] of table names with each entry being an array
          # of columns that start with encrypted_
          #
          # Each job class finds them once, with its own connection, the first time that they are needed, also when
          # several threads need them at the same time. When finding them raises an exception, or is interrupted, they
          # are found again the next time.
          def self.encrypted_columns
            delay = @encrypted_columns
            delay.value!
          ensure
            # A Delay keeps the exception that its block raised, and one that was interrupted, such as by a Timeout or
            # Thread#kill, stays unfinished: either would raise every time.
            reset_encrypted_columns if !delay.fulfilled? && delay.equal?(@encrypted_columns)
          end

          # Forget the encrypted columns found, so that they are found again the next time that they are needed,
          # such as after a migration adds an encrypted column.
          def self.reset_encrypted_columns
            @encrypted_columns = Concurrent::Delay.new { find_encrypted_columns }
          end

          def self.inherited(subclass)
            super
            subclass.reset_encrypted_columns
          end

          reset_encrypted_columns

          # Re-encrypt all `encrypted_` columns in the relational database.
          # Queues a Job for each table that needs re-encryption.
          def self.start(**args)
            encrypted_columns.keys.collect do |table|
              create!(table_name: table, description: table, **args)
            end
          end

          # Re-encrypt all encrypted columns for the named table.
          # Does not use AR models since we do not have models for all tables.
          def perform(range)
            start_id = range.first_id
            end_id   = range.last_id

            columns = self.class.encrypted_columns[table_name]
            unless columns&.size&.positive?
              logger.error "No columns for table: #{table_name} from #{start_id} to #{end_id}"
              return
            end

            logger.info "Processing: #{table_name} from #{start_id} to #{end_id}"
            connection = self.class.connection
            selected   = columns.map { |column| connection.quote_column_name(column) }.join(", ")
            sql        = "select id, #{selected} from #{quoted_table_name} where id >= #{start_id} and id <= #{end_id}"

            # Use AR to fetch all the records, whose rows Active Record may freeze.
            connection.select_rows(sql).each do |id, *values|
              changes = columns.zip(values).filter_map do |column, value|
                # Skip blank values, which are not encrypted.
                next if value.blank?

                new_value = re_encrypt(value)
                next if new_value == value

                [connection.quote_column_name(column), connection.quote(value), connection.quote(new_value)]
              end
              if changes.empty?
                logger.trace { "Skipping empty values #{table_name}:#{id}" }
              else
                update_row(connection, id, changes)
              end
            end
          end

          # Returns a database connection.
          #
          # Override this method to support other ways of obtaining a thread specific database connection.
          def self.connection
            ActiveRecord::Base.connection
          end

          def self.find_encrypted_columns
            h = {}
            connection.tables.each do |table|
              columns = connection.columns(table)
              columns.each do |column|
                if column.name.start_with?("encrypted_")
                  add_column = column.name
                  (h[table] ||= []) << add_column if add_column
                end
              end
            end
            h
          end

          private_class_method :find_encrypted_columns

          private

          def quoted_table_name
            @quoted_table_name ||= self.class.connection.quote_table_name(table_name)
          end

          # Writes the supplied changes to the row with the supplied id: each `[column, value, new_value]`, quoted, sets
          # the column to its new value only while it still holds the value that was read, so that a value that the
          # application wrote since then is kept, rather than overwritten, since the job runs against a live database.
          #
          # Every column in one update, which changes none of them when the application wrote any one of them since
          # then: each column is then updated on its own, as is a single column, so that each of the others is still
          # encrypted again with the current key, and each column whose value the application changed is logged and kept.
          def update_row(connection, id, changes)
            return if changes.size > 1 && update_columns(connection, id, changes).positive?

            changes.each do |change|
              next if update_columns(connection, id, [change]).positive?

              logger.warn("Skipping #{change.first} of #{table_name}:#{id}, whose encrypted value changed after it " \
                          "was read, keeping its new value")
            end
          end

          # Returns [Integer] the number of rows updated: 1 when each of the supplied columns of the row with the supplied
          # id still holds the value that was read, see #update_row, which sets each to its new value, otherwise 0.
          def update_columns(connection, id, changes)
            assignments = changes.map { |column, _value, new_value| "#{column} = #{new_value}" }.join(", ")
            conditions  = changes.map { |column, value, _new_value| "#{column} = #{value}" }.join(" and ")
            update      = "update #{quoted_table_name} set #{assignments} where id=#{connection.quote(id)} and #{conditions}"
            logger.trace { update }
            connection.update(update)
          end

          # Returns [String] the supplied value encrypted again with the current key, compressed when it was, as its
          # Symmetric Encryption header says, and with a random IV when it had one, see #random_iv?, so that equal values
          # do not become equal ciphertexts, while a value encrypted without one, so that it can be queried, can still be
          # queried. A value without a header had neither.
          def re_encrypt(encrypted_value)
            return encrypted_value if (encrypted_value == "") || encrypted_value.nil?

            value  = SymmetricEncryption.decrypt(encrypted_value)
            header = SymmetricEncryption.header(encrypted_value)
            SymmetricEncryption.encrypt(
              value,
              random_iv: header ? random_iv?(encrypted_value, value, header) : false,
              compress:  header ? header.compressed? : false
            )
          end

          # Returns [true|false] whether the supplied encrypted value, whose decrypted value and header are supplied,
          # was encrypted with a random IV.
          #
          # A value without an IV in its header was not, and one with an IV in its header was, unless an authenticated
          # cipher encrypted it. An authenticated cipher, such as `aes-256-gcm`, keeps the IV of every value in its
          # header, also of a value that it encrypted without a random IV, whose IV it derives from the value, so that
          # the value is always encrypted the same way: such a value is the one that the cipher that encrypted it returns
          # for it again without a random IV. Symmetric Encryption 4.6 has no authenticated ciphers, nor
          # Header#authenticated?.
          def random_iv?(encrypted_value, value, header)
            return false unless header.iv
            return true unless header.respond_to?(:authenticated?) && header.authenticated?

            header.cipher.encrypt(value, random_iv: false, compress: header.compressed?) != encrypted_value
          end

          # Upload the range of ids of all rows in the specified table, highest ids first, one range per slice, see
          # RocketJob::Batch::RangeContract, which also counts each id as a record.
          def upload_records
            start_id = self.class.connection.select_value("select min(id) from #{quoted_table_name}").to_i
            last_id  = self.class.connection.select_value("select max(id) from #{quoted_table_name}").to_i
            return self.record_count = 0 unless last_id.positive?

            upload(last_id..start_id)
          end
        end
      end
    end
  end
end

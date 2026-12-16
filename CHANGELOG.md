# Change Log

All notable changes to this project will be documented in this file.
This project adheres to [Semantic Versioning](http://semver.org/).

## [Unreleased]

### Breaking changes

- A slice whose callbacks halt before its records are processed, such as a `before_slice` callback that calls
  `throw(:abort)`, or an `around_slice` callback that does not yield, fails with
  `RocketJob::Batch::Worker::SliceHalted`, as it does when a `before_slice` callback raises, so that the job fails once
  only failed slices are left, and its retry processes the records. Rocket Job 7 destroyed such a slice as though its
  records had been processed, so they were lost without a word, and the job could complete without them. The
  `after_slice` callbacks no longer run once a `before_slice` callback halted, until a retry processes the slice, while
  an `around_slice` callback that does not yield skips only those registered after it, and a slice whose callback also
  paused, failed or aborted the job goes back to the queue, as when a `before_slice` callback only stops the job. In a
  job that includes `RocketJob::Plugins::Transaction`, the transaction of such a slice rolls back what its callbacks
  changed, where Rocket Job 7 committed it. To skip the records of a slice on purpose, skip them in `#perform` instead,
  see the upgrade guide.
- `upload` of a Range, such as `upload(200..421, columns: [:id])`, raises `ArgumentError` for `columns:` before it
  uploads anything, where Rocket Job 7 ignored it, since a range has no columns: it uploads one `[first_id, last_id]`
  record per slice. Remove `columns:` from the upload of a range.
- The cells of a spreadsheet, such as `.xlsx`, are uploaded into an input category without the cleaning of the text
  of a file, since IOStreams makes their CSV text itself: a tab in a cell is kept, where Rocket Job 7 removed it, as
  a category in a format such as CSV removes each non-printable character of the text of a file.
- An output category with a format no longer renders each result itself: IOStreams writes the results of each slice
  in the format, by the category's schema, and the download writes the header row once. `#perform` returns a Hash, or
  an Array of the values of the fields in order. A String raises `ArgumentError`, where Rocket Job 7 raised
  `IOStreams::Errors::TypeMismatch` for it, so only the exception class changes, apart from a blank String, which
  Rocket Job 7 treated as `nil`. A `nil` that the category keeps (`nils: true`) is written as an empty row, such as
  `,` in CSV, where v7 wrote a blank line. Output that v7 wrote is still downloaded line for line.
  `Category::Output#render` and `#render_header` are removed; `#header_line` returns the header row.
- The records of a slice that Rocket Job 7 uploaded, or that `upload_slice` uploads into a category with a format,
  are read by IOStreams together, as the slices of a file are, rather than one at a time by `IOStreams::Tabular`,
  which Rocket Job no longer uses. `Category::Input#tabular` and `#parse_record` are removed; `#parse` still parses
  one record. The records of such a slice must all be of one kind, such as all lines or all Hashes, and an Array with
  more values than the columns that Rocket Job 7 uploaded raises `IOStreams::Errors::InvalidHeader`, where its extra
  values were dropped, as does a Hash that holds none of the columns, where it was read as `{}`. A line of a format
  with a header row, such as CSV, without columns or a schema, raises IOStreams' `ArgumentError`, which says to set a
  schema. A range can now be uploaded into a category in the `:array` format without a schema, as into `:json` or
  `:hash`.
- Removed the category options that Rocket Job 7.1 and 7.2 deprecate, since a category's `schema` replaces them:
  - `format_options`, the layout of a fixed width file. A category with `format: :fixed` needs a schema, with the
    `width` of each field, without which IOStreams 3.0 raises `ArgumentError`.
  - An input category's `allowed_columns`, `required_columns`, `skip_unknown` and `header_cleanser`, and an output
    category's `columns`. The same options supplied to `upload`, such as `allowed_columns:` or `cleanse_header:`,
    raise `ArgumentError`. A `:csv`, `:psv` or `:fixed` output category needs a schema, whose fields are the columns
    that it writes.
  - An input category's `columns`, for a file without a header row: v8 does not set them, since each slice of a file
    holds its header row. Uploading a file without a schema into a category saved with `columns` raises
    `ArgumentError`, rather than reading the file by them, as does reading the records of a category saved with
    columns that were not cleansed. Also removed `#cleanse_header!` of an input category, which cleansed
    them.
  - The `:array` upload mode, an input category's `mode: :array` and the `stream_mode: :array` of `upload`. An
    upload raises `ArgumentError` for it, also for a category saved with it, which stays valid, so that the next run
    of a scheduled job with it is still created. The Arrays of a file that Rocket Job 7 uploaded in the `:array` mode
    are still processed.

  A job class that defines a category with one raises `ArgumentError` when it is loaded, naming it, and so does a
  Dirmon entry or an `UploadFileJob` whose properties hold one when it builds its job, which also fails validation
  when it is saved. A category that was saved with one, such as that of a scheduled job, raises `ArgumentError` when it
  reads or writes its records, rather than reading them as though the option were not set. An option that is blank, or
  at its default, such as a blank `format_options`, or `skip_unknown: false`, which Rocket Job 7 saved with every
  input category, is ignored. Upgrade to 7.1, then 7.2, and then 7.3 first, and replace each one there, since their
  deprecation warnings, 7.2's `RocketJob::SchemaProposal.report` and 7.3's `bin/rails rocket_job:upgrade:check` find
  them, none of which v8 has, see the upgrade guide.
- Removed `RocketJob::Plugins::Restart`, deprecated in v6, use `RocketJob::Plugins::Cron`; `RocketJob::LookupCollection`,
  which was unused, and whose `upload` always raised `ArgumentError`; and `#work_first_slice` of a batch job,
  deprecated in v6. A batch job saved by v5, and never saved since, is no longer translated into v6 categories when
  it is read. See the upgrade guide.
- Removed the batch job methods `upload_arel`, `upload_mongo_query`, `upload_integer_range` and
  `upload_integer_range_in_reverse_order`, deprecated in v6. Call `upload` with the relation, query or range instead,
  such as `upload(User.where(country_code: "US"), columns: %i[name zip_code])` or `upload(200..421)`, including in
  the `before_code` of an `OnDemandBatchJob`, whose documentation showed `upload_arel`. Also removed
  `upload_file_name` and `upload_file_name=` of a batch job, deprecated in v6, which read and set the `file_name` of
  its input category: use `input_category.file_name` instead. See the upgrade guide.
- Removed the `on_first:` option of `upload`, which Rocket Job 7.2 deprecates, and which raises `ArgumentError`.
  Rocket Job reads the header row itself, and the category's schema checks its columns. For a file without a header
  row, such as JSON or fixed width, the lambda was called with the first record, which was then not uploaded: every
  record of such a file is uploaded, so to leave one out, upload with a block that writes the other lines. See the
  upgrade guide.
- Removed the `delimiter:`, `buffer_size:` and `embedded_within:` options of `upload`, which Rocket Job 7.2 deprecates,
  and which raise `ArgumentError`, as does any other option that `upload` of a file does not take. IOStreams detects
  the line endings of a file, and the input category's format, such as CSV, reads a quoted value that holds line
  breaks.
- `upload` of an Active Record relation reads it with IOStreams 3.0, as one query that the database streams, rather
  than with `find_each`, without building a model for each row. The rows are uploaded in the order of the relation,
  and within its limit, where Rocket Job 7 uploaded them in the order of their ids. Each column is read as `pluck`
  reads it, so a reader that the model overrides is not called. The query is read on a connection of its own, so it
  uploads the rows that were committed, rather than those that an open transaction of the caller wrote, and the pool
  of the model needs a connection free besides that of the caller. The query stays open until every row is uploaded,
  so upload a very large table in batches. A database whose driver cannot stream a query raises `ArgumentError`:
  any but PostgreSQL, MySQL with `mysql2`, or SQLite with `sqlite3`. Upload the batches of the relation instead. A
  relation that loads associations with `includes` raises `ArgumentError`, also in batches: join their tables with
  `joins` instead. A relation, and its batches, need Active Record 7.2 or later, and raise `ArgumentError` for an
  earlier version, where a block of `upload` can write the records instead. `upload` still raises `ArgumentError` for
  a query with a block: write the records in a block of `upload` instead. See the upgrade guide.
- `.from_properties(nil)` of a batch job builds a job with the defaults, as it does for a job that is not a batch
  job. Previously it raised `NoMethodError`, such as when Mission Control saved a Dirmon entry for a batch job
  without changing its properties.
- A batch job that is retried, or requeued, while in `before_batch` removes the slices that its `before_batch`
  callbacks uploaded, and restores its `record_count`, and the file name and format of each input
  category, as they were when the callbacks started, so that they upload the input again without duplicating it.
  Previously the slices that they uploaded were kept, so a retry uploaded the input a second time. Slices uploaded
  before the job started are kept. Each slice uploaded by `before_batch` records it in its new `upload_id`, and the
  job keeps what it restores in its new `before_batch_state` while the callbacks run.
- A file in a `format`, such as CSV, is uploaded into an input category without a `schema` in slices that each hold its
  header row, as it is with a schema, rather than keeping the header row in the category's `columns`, which are not set.
  `#perform` receives the same Hash for each line, apart from a row of a delimited format, such as CSV or PSV, whose
  values are all blank, such as `,`, which gives nil rather than a Hash of nils. So a second file with a header row can
  be uploaded into the same input category, and its lines are read by its own header row: previously the second file's
  header row was stored as a record, and its lines were read with the first file's columns. In the `:hash` mode the
  lines are uploaded once each one is parsed, rather than as Hashes. The block of `upload` writes the lines of a file
  into such a category, or Hashes, or Arrays after a header row, as its first record says, which are held as typed
  values, as in the `:hash` and `:array` formats. A record of another kind than the first raises `ArgumentError`, as
  do options that read the lines of a file, such as `delimiter:`, and a schema set on the path of the upload. A
  category without a format, or in a format whose rows are not lines, such as `:hash`, `:array` or Parquet, uploads
  each record. Without a format `#perform` receives it as MongoDB stored it. In the `:hash` and
  `:array` formats a `Date` stays a `Date` rather than coming back as a `Time`, a Symbol becomes a String, also in an
  Array or as the key of a nested Hash, and a `Time` keeps its offset. The lines of a CSV file that `upload_slice`
  uploads after a file are no longer read by the header row of that file, which the category no longer keeps. See the
  upgrade guide.
- An input category's `validate_rows: true`, and the `validate_rows:` of `upload`, replace its `mode: :hash` and the
  `stream_mode:` of `upload`: each line of a file in the category's format is parsed while it is uploaded, so that a
  file with a line that cannot be read uploads nothing, and the slices hold the lines. A category's `mode` is still
  read, so a saved `mode: :hash` validates the rows of a file in a format, unless the category's `validate_rows` is
  false, and has no effect without one, as in 7.0. A query or a range is not validated.
  `stream_mode:` raises `ArgumentError`, with any value. Its `:hash` read a file into a category without a format as
  Hashes: set the category's `format: :auto` instead. `validate_rows: true` without a format raises `ArgumentError`,
  and is not valid on a category. `Category::Input#check_upload` and `#upload_validates_rows?` replace
  `#upload_mode`. See the upgrade guide.
- `RocketJob::Plugins::Transaction` wraps each slice of a batch job in a transaction, and
  `RocketJob::Plugins::ThrottleDependentJobs` throttles its slices, whether the job includes them before or after
  `RocketJob::Batch`, as documented. Previously a job that included `Transaction` first had a transaction around
  each record instead, and one that included `ThrottleDependentJobs` first did not throttle its slices.
- `RocketJob::Plugins::Singleton` does not save a job while another of its class is paused, as its documentation
  and its error message say. Previously only a running or queued job prevented it.
- Dirmon only skips the files in its archive directory, and in the directories within it: within a directory named
  as a relative `archive_directory`, such as `archive`, below the directory that the entry's pattern starts in, or
  within an absolute one. Previously it skipped every file whose path contained the name of the archive directory
  anywhere, such as `archived_orders.csv`, the files in `/data/archive_2026`, or every file that a pattern such as
  `/srv/archive/incoming/*.csv` matched, so those files are processed after the upgrade. Move such files elsewhere
  first if they must not be processed.
- Uploading a range of integers, such as `upload(200..421)`, returns, and adds to `record_count`, the number of
  integers in it, 222, where it was the number of ranges, one per slice of `slice_size` integers, 3. So
  `percent_complete` follows the ranges as they are processed, where it stayed 0 until the job completed. Each slice
  still holds one `[first_id, last_id]` record. What reads `record_count` counts the integers too:
  `RocketJob::Batch::LowerPriority` lowers the priority of such a job by one for each `lower_priority_count`
  integers, rather than ranges, and the `records_per_hour` of its `status` is the integers processed per hour.
- Uploading a range that excludes its end, such as `upload(200...421)`, does not upload that end. Previously it was
  uploaded, as if the range were `200..421`. A range without an end or a beginning, such as `200..`, raises
  `ArgumentError`, where it raised `RangeError`, and a descending range of negative integers, such as `-1..-25`,
  uploads each integer once. Previously each of its slices started at its lowest integer, so they overlapped.
- Require IOStreams 3.0, and so Ruby 3.3 or later, which IOStreams 3.0 requires (was Ruby 3.2). Rocket Job requires
  Ruby 3.3.1 or later, since Ruby 3.3.0 raises a `SyntaxError` for an anonymous block argument passed on from inside a
  block, as Rocket Job does, which Ruby 3.2 and 3.3.1 allow.
- Require Semantic Logger 6.0 (was 5.0), a pre-release until 6.0.0 is released, and so, in a Rails application,
  Rails Semantic Logger 6.0. Once a metric appender is added, each metric that Rocket Job records, such as the
  duration of each job, is recorded whatever the log level, such as on a server started with `--log_level warn`,
  where Semantic Logger 5 recorded it only when its log entry was logged. Rocket Job 7.3 runs on Semantic Logger 5
  or 6, so upgrade Semantic Logger first, on 7.3, see
  [Semantic Logger v6 is required](https://rocketjob.reidmorrison.com/upgrading.html#semantic-logger-v6-is-required).
- Require Symmetric Encryption 5.0 (was 4.6). The data that an existing `symmetric-encryption.yml` encrypted stays
  readable, but Symmetric Encryption 5 refuses some configurations when it loads them, such as a key or iv of the
  wrong length, so a server that started under 4.6 can fail to start under 5. Data that cannot be decrypted raises
  `SymmetricEncryption::DecryptionError` rather than `OpenSSL::Cipher::CipherError`, and IOStreams 3.0 reports a
  damaged `.enc` file as `IOStreams::Errors::MissingKey` rather than `IOStreams::Errors::Corrupt`, unless Symmetric
  Encryption's own format is registered for `.enc`, as the upgrade guide shows. Rocket Job 7.3 requires
  Symmetric Encryption 4.6, so it is upgraded with Rocket Job, see
  [Symmetric Encryption v5 is required](https://rocketjob.reidmorrison.com/upgrading.html#symmetric-encryption-v5-is-required).
- Rocket Job no longer changes how the MongoDB driver logs its commands. It replaced the driver's line as a command
  starts and its line as it completes with one `Mongo` debug entry, with its duration and the whole command, for
  every client of the process, which kept Rails Semantic Logger 6 from logging its own structured entry for each
  command. The entry could also hold a command that another thread had started meanwhile. Now, in a Rails
  application, Rails Semantic Logger 6 logs each command. Elsewhere the driver logs its own lines through
  `Mongo::Logger.logger`, with each command cut to its first 250 characters unless a client sets
  `truncate_logs: false`. The `rocketjob` command keeps that logger at the server's log level, rather than at the
  level that Mongoid gives it from its `log_level`, so `--log_level debug` still logs the commands, see
  [MongoDB commands are logged as the driver logs them](https://rocketjob.reidmorrison.com/upgrading.html#mongodb-commands-are-logged-as-the-driver-logs-them).
- Uploaded files are read as UTF-8 text, and a UTF-8 byte order mark at the start of a file is removed.
  Previously the lines were binary strings, so uploading any file with a non-ASCII character, without
  setting `option(:encode, encoding: "UTF-8")` on the path, raised `Encoding::UndefinedConversionError`
  when the slice was saved. A file that is not valid UTF-8 still raises
  `Encoding::UndefinedConversionError`, now while it is read, unless its encoding is set on the path,
  for example `IOStreams.path("file.csv").encoding("Windows-1252:UTF-8")`.
- Tabular uploads, such as CSV, keep non-ASCII characters. Previously every non-ASCII character was
  removed, so `José` was uploaded as `Jos`. Non-printable characters, and characters that are not
  valid in the file's encoding, are still removed.

  Both changes fix data handling, but any code that depends on uploaded records being ASCII only, for
  example a fixed width layout, a downstream system that rejects other characters, or a comparison
  with previously processed output, will now see the non-ASCII characters. To keep removing them
  from a tabular upload, set the encoding on the path:

  ~~~ruby
  job.upload(IOStreams.path("file.csv").encoding("US-ASCII"))
  ~~~
- Fixed width uploads are read as ASCII, which IOStreams 3.0 uses for the fixed width format, so a file
  with any other character raises `IOStreams::Errors::InvalidEncoding` and nothing is uploaded.
  Previously each byte of a character that is not ASCII became a space. Set the file's encoding on the
  path to keep its characters, such as `IOStreams.path("file.txt").encoding("ISO-8859-1:UTF-8")`, or
  `"IBM037:UTF-8"` for EBCDIC, or `encoding("UTF-8")` when the sizes count UTF-8 characters, or
  `encoding(replace: " ")` to replace them with spaces as before.
- Fixed width output is downloaded as ASCII, so a value that is not ASCII raises
  `Encoding::UndefinedConversionError` when the output is downloaded. Previously it was written as UTF-8,
  so a line with such a character was longer, in bytes, than its layout, which a program that counts
  bytes, such as one on a mainframe, reads into the wrong columns. Set the encoding of the download path,
  such as `IOStreams.path("file.txt").encoding("ISO-8859-1")`, or `encoding(replace: " ")`.
- Output written by the `:bz2` and `:encrypted_bz2` serializers is written in the output category's
  `encoding`, or the format's own, such as ASCII for fixed width, when each slice is written, since its
  slices are downloaded as they are. So fixed width output with a value that is not ASCII now fails its
  slice, where it was written as UTF-8, a line longer than its layout. Set the output category's
  `encoding`, such as `"ISO-8859-1"`. An encoding set on the download path of such output raises
  `ArgumentError`, where it changed the compressed data.
- A fixed width `:integer` or `:float` column that holds text that is not a number, such as `N/A`, fails
  its record with `IOStreams::Errors::InvalidValue`, as IOStreams 3.0 reads it. Previously it was read as
  `0`, or as the number that its leading digits make. Writing a fraction to an `:integer` column also
  raises, where it was truncated.
- `upload` raises `ArgumentError` when it is given `format:`, `format_options:`, `schema:` or
  `default_format:`, since IOStreams 3.0 reads them only from the path. Set them on the input category,
  or on the path that is uploaded, instead.
- A `Time` that a job returns to a CSV, PSV or fixed width output category is written in ISO 8601, such as
  `2026-10-13T09:30:00Z`, where it was `2026-10-13 09:30:00 UTC`. A JSON output category writes all of its fraction of a second, such as
  `2026-10-13T09:30:00.123456Z`, where it was `2026-10-13T09:30:00.123Z`, and none for a whole second, such as
  `2026-10-13T09:30:00Z`, where it was `2026-10-13T09:30:00.000Z`, as IOStreams 3.0 writes them.
- A header row is cleansed as IOStreams 3.0 cleanses it, which keeps the letters and digits that are not ASCII, and
  treats whitespace that is not ASCII, such as a no-break space, as a space. So the column `Prénom` is `prénom`,
  where it was `prnom`, and `First Name` with a no-break space is `first_name`, where it was `firstname`, which
  changes the keys of the records that `#perform` receives, without a schema.
- A Dirmon entry, and an `UploadFileJob`, check the category properties that they hold for a batch job when
  they are saved, so an entry that was saved before can now fail validation and must be corrected before it can
  be saved again. An `UploadFileJob` checks its job class and properties only when it is created, or when its
  `job_class_name` or `properties` change, so one that was saved before can still be aborted, retried or paused,
  and fails when it runs until they are corrected:
  - Each value is validated, such as an `encoding` that is not valid, or an `invalid_characters` that is
    not one of its values. Previously the values were only checked when the job was created, so every file
    that a Dirmon entry found failed.
  - The names of the category properties are checked for a batch job. Previously only those of a job
    without categories were checked.
  - A category that the job does not define, such as an output category of a job without any, is rejected.
  - `input_categories` and `output_categories` must each be a list of the properties of each category.
  - A job without categories rejects `input_categories` and `output_categories`, since it cannot be built
    from them. Previously their names were checked as though it had categories.

  Each error names the category, such as `Input category main: Encoding "UTF-16" writes a byte order
  mark ...`, or `Input category main: Unknown property: blah`, which replaces the message
  `Unknown Property in input_categories: Attempted to set a value for blah.input_categories ...`.
  The job class decides, see `.property_errors`, and asks each category, see
  `RocketJob::Category::Base#property_errors`, without building the job.
- `.from_properties` of a batch job merges category properties whose keys are Symbols onto the categories
  that the job defines, as it did for String keys. Previously they replaced the job's categories.
- `RocketJob::Jobs::ReEncrypt::RelationalJob#perform` receives each range as a record of
  `RocketJob::Batch::RangeContract`, rather than the Array `[first_id, last_id]`. A subclass that overrides `perform`
  reads `range.first_id` and `range.last_id`, or `range.to_range`: `start_id, end_id = range` now sets `start_id` to
  the record and `end_id` to `nil`, without raising.
- Each log entry written while a job runs is tagged with the job's id as `job_id`, rather than `job`, which is the
  name that Rails Semantic Logger's Logs dashboard filters by. Searches and alerts on the `job` tag must use `job_id`.
  Each entry is also tagged with the job's class as `job_class`, which the Logs dashboard filters by too.
  A job that Active Job runs on Rocket Job is tagged with the class of the Active Job as `job_class` and the id that
  Active Job gave it as `job_id`, as Active Job tags the entries that the job logs itself, and with its own id as
  `provider_job_id`. The entry with which Dirmon logs an Upload File Job that it creates names the id of the job that
  it will upload into as `downstream_job_id`, where it was `job_id`.
- Rocket Job's metrics are renamed to follow the OpenTelemetry semantic conventions, such as
  `messaging.process.duration` where it was `MyJob/perform`, with the class of the job as the dimension
  `rocket_job.job.class`, and are recorded through the `RocketJob` logger rather than the logger of each job class,
  see [Metrics follow the OpenTelemetry names](https://rocketjob.reidmorrison.com/upgrading.html#metrics-follow-the-opentelemetry-names).
- `rocketjob` without Rails requires the gems of the default group of the Gemfile, those outside any group, as well
  as those of the group of its environment, as a Rails application does. It required only the latter, so a job that
  used a gem of the default group without requiring it could not run. A gem of the default group that cannot be
  required when the server starts, rather than later by the code that needs it, now stops the server as it starts:
  mark such a gem `require: false` in the Gemfile.
- `perform_now` runs a job that includes `RocketJob::Plugins::Cron` or `RocketJob::Plugins::ProcessingWindow`, and
  that is not saved, such as one built with `new`, in memory, without saving it, as it runs any other job. Run that
  way, a Cron job no longer schedules its next instance: rescheduling it, as it started, or once it completed, failed
  or was aborted, saved the job and created the next scheduled instance. Use `create!` to schedule a Cron job. A
  ProcessingWindow job run that way runs now, also outside its processing window, where it was saved and queued
  instead. A saved job, such as `MyCronJob.queued.first.perform_now`, is still rescheduled, or requeued outside its
  processing window, as before.

### Security

- Dirmon skips a local file that is a symbolic link, with a warning that names it, rather than moving and processing
  the file that it refers to, which can be in a directory that the entry does not watch: anyone who could create a
  link in a watched directory could make Dirmon move and process another file. Move or copy a file into a watched
  directory, rather than linking it there. The files of a directory that is reached through a symbolic link, such as a
  watched directory that is itself a link, are still processed.
- A Dirmon entry whose pattern is a url with a `.` or `..` directory, also percent-encoded, such as
  `sftp://host/allowed/../secret/*.csv`, is not valid, and a file whose name has such a directory, such as one that an
  entry saved before this release finds, is never within a whitelisted path. A store such as SFTP has no real paths
  that resolve them, so such a pattern passed the whitelisted path `sftp://host/allowed`, and its files, in `/secret`,
  were moved and uploaded. Write the pattern without them. A local pattern can still have them, since its files are
  compared by their real paths.
- A Dirmon whitelist path only admits the files within that directory. Previously it admitted any path that started
  with the same characters, so the whitelisted `/data/in` also admitted the files of `/data/inbox` and
  `/data/in_other`.
- With `format: :auto`, renaming an upload from `.csv` to `.json` bypassed `allowed_columns` and
  `required_columns`, which are removed, see above. The schema that replaces them also applies to the keys of
  JSON records.
- Dirmon's log messages, the original file name that it records on each `UploadFileJob`, and its list
  of the files waiting to stabilize, no longer include the user name, password or query of a url, such
  as `sftp://user:password@host/file.csv`, and neither does the description of a `CopyFileJob`. They
  use the display name of the path, see `IOStreams::Path#display_name`. A file that is waiting to
  stabilize when Dirmon is upgraded is picked up one scan later, since that list is now also keyed by
  the entry.
- `RocketJob::DirmonEntry#pattern_display_name`, which is new in this release, see below, does not show the user
  name or password of a remote pattern whose host holds a pattern character, such as
  `sftp://user:secret@ho{st/in/*.csv`, or that IOStreams cannot read, such as an IPv6 address with a zone,
  `sftp://user:secret@[fe80::1%25en0]/in/*.csv`, or an S3 url whose key or secret holds a pattern character. Such a
  pattern is shown as `(not a valid path)`, since splitting it at its first pattern character would show them.

### New features

- Rocket Job records how long each job waits for a worker and runs, the jobs created, the records of each slice and
  each time a throttle holds back a job or a slice, as OpenTelemetry metrics through Semantic Logger, beside the
  durations of each simple job, slice and batch callback that it already recorded, see
  [Metrics](https://rocketjob.reidmorrison.com/guide.html#metrics). An Active Job that Rocket Job runs is recorded,
  and counted in `rocket_job.job.count`, under the class of the Active Job as `rocket_job.job.class`, rather than as
  `RocketJob::Jobs::ActiveJob`.
- Each server reports its busy and idle workers as the `rocket_job.worker.count` metric, and with
  `RocketJob::Config.report_job_counts = true` the jobs of each class in each state, how long the job queued the
  longest has waited, and the slices that the running batch jobs have left, as the gauges `rocket_job.job.count`,
  `rocket_job.queue.latency` and `rocket_job.slice.count`. It reads them from MongoDB on threads of their own, so that
  a slow read never holds up the export of the other metrics of the process: each interval reports the counts read at
  the previous one.
- `bin/rails generate rocket_job:observability` adds a Rocket Job dashboard to the local observability stack that
  `bin/rails generate rails_semantic_logger:observability` writes, see
  [Dashboard](https://rocketjob.reidmorrison.com/guide.html#dashboard). Each job class on it links to the entries
  logged while its jobs ran, by any logger, on the stack's Logs dashboard.
- A batch job declares the contract of its main input category with `input_contract`, as a block of fields or an
  `IOStreams::Contract` class, and `#perform` receives a record of the contract for each record, such as
  `order.amount`, whatever the source: a file in any format, a query, a range, or the Hashes or Arrays of
  `upload_slice`. Each value is converted to the type of its field, and a value that cannot be fails its slice with
  `IOStreams::Errors::InvalidValue`, naming the field, record and line. A blank row is skipped, and still counts as a
  record. With a contract, the main input category reads the format of each file from its name (`:auto`) unless the
  job class sets one. A job without a contract is unchanged.
- An upload of a file, or of the lines that the block of `upload` writes, into the main input category of a job with
  a contract checks their columns against the contract before it writes the first slice, and raises
  `IOStreams::Errors::InvalidHeader` naming each column that the contract requires and the source does not have, so
  that nothing is uploaded. A Parquet file is also checked for a column whose type can never be that of its field
  (`IOStreams::Errors::IncompatibleType`). Each slice still holds the lines and header row of the file as they are.
  A file uploaded into a main input category without a format raises `ArgumentError`. The columns of a query, and
  the records that the block writes in a format whose rows are values, such as `:hash`, are checked by the workers.
  The values are checked by the workers, or at upload with `validate_rows: true`.
- `input_contract_errors(path, properties)` on a batch job class returns every reason that a file cannot be read
  through its contract, such as each required column that it does not have, reading only the start of the file and
  without building the job, so that a web request that accepts a file can report every problem at once.
- A batch job with a contract is not valid when the schema of its main input category would read files that do not
  meet the contract, such as a schema that does not require a field that the contract requires, see
  `IOStreams::Schema#contract_errors`. It is checked for a new job, or one whose categories changed, and in the
  properties of a Dirmon entry or an `UploadFileJob`, without a file. A schema held in a file is checked at upload.
- The block of `upload`, in an input category with a format of lines, such as CSV or JSON, also takes Hashes, or
  Arrays after a header row, as the first record that it writes says, which IOStreams holds as typed values and the
  workers read by the category's schema, as Rocket Job 7 took them. Records of another kind than the first raise.
- `RocketJob::Batch::RangeContract` is the input contract of a job that uploads a range of integers, whose
  `#perform` receives each range as a record of its `first_id` and `last_id`, and `to_range`, the Range of its ids.
  `RocketJob::Jobs::ReEncrypt::RelationalJob` declares it, and uploads its range with `upload`, so that its `record_count` is the number of ids, rather than the
  number of slices times `slice_size`.
- An input category in the `:text` format, or `:auto` with a `.text` file, gives `#perform` each line as a String
  without a schema, a blank line too, where it raised `IOStreams::Errors::InvalidHeader`. With a schema, each line is
  read by its fields. Rocket Job 7 read a `.text` file with `:auto` as CSV.
- `upload` of an Active Record relation, or its batches, or a Mongoid query, into an input category with a `format`,
  such as CSV or JSON, uploads its rows in that format, after the names of the columns, as a file of the query would
  hold them, so that `#perform` receives each row as the rows of a file in that format. In a format with a header
  row it raised `ArgumentError`. Without a format, the value of each row of one column, or an Array of its values, is
  uploaded as before, except that a date column of an Active Record query arrives as a `Date` rather than a `Time`.
- IOStreams writes the slices of every upload of a file or a query, and of a `Range`, see `IOStreams::Slice::Target`:
  the lines of a file in its format, the text of each row of a file without a format as it is, in the IOStreams
  `:text` format, also for a file named `.csv`, the typed records of a file in the `:hash` or Parquet format, or the rows of
  the `:array` format, the rows of a query, and one `[first_id, last_id]` per slice for a range. Each slice holds its
  rows as an `IOStreams::Slice`, with the record number of each one, and for the lines of a file their line numbers, so
  a worker of Rocket Job 7 fails such a slice rather than processing none of it. The records that the block of `upload`
  writes into a category without a format, which can be any object, are still stored as they are, as Rocket Job 7
  stored them, as are those of `upload_slice`. A spreadsheet, such as `.xlsx`, uploaded into a category without a
  format is uploaded as the CSV text of each row, its header row too, as Rocket Job 7 uploaded it, but a cell that
  holds a line break stays in its row, where Rocket Job 7 split it into two records. With or without a format, each
  cell is read as the text that it shows, such as `1001` rather than `1001.0`, and `2020-01-02` rather than
  `2020-01-02 00:00:00 -0500`.
- The block of `upload` into an input category in the `:array` format writes its header row first, as a file in that
  format holds it, so that `#perform` receives each row after it as a Hash of the columns. Each Array was uploaded as
  a record.

- The line of its file that a record starts on: `rocket_job_line_number` while it is processed, a `line` log tag
  beside `record`, and `Sliced::Slice#line_number_at(index)`, for the rows of a file. It counts the header row, blank
  lines, and each line of a quoted value with line breaks, as a text editor does, from IOStreams 3.0, which holds the
  numbers of each row in its slice. It is nil for records that are not the lines of a file, such as those of a query,
  of Parquet, or of a slice that Rocket Job 7 uploaded. `Sliced::Slice#record_number_at(index)` answers the record
  number of any record of a slice.

- A batch job parses each record in its input category, and renders each result in its output category, in the
  loop that processes its slices, rather than in perform callbacks. So a batch job without perform callbacks of its
  own skips running them for each record, which doubled the records per second of a job whose `#perform` does no
  work, from 59,000 to 117,000, or 43,000 to 93,000 with output. Callbacks see the same values as before: the parsed
  record in `before_perform`, and the result of `#perform` before it is rendered in `after_perform`, except for a
  perform callback defined before the job includes `RocketJob::Batch`, which now also sees the parsed record, and the
  result before it is rendered.
- On JRuby, `upload` streams an Active Record relation on PostgreSQL, MySQL and SQLite with the adapters of AR-JDBC,
  as IOStreams 3.0 reads it there, see [JRuby](https://iostreams.reidmorrison.com/queries#jruby), rather than raising
  `ArgumentError` for SQLite, the only one of them that the tests of Rocket Job read. The JRuby tests of CI now fail the
  build when they fail, rather than being ignored.
- `upload` uploads the batches of an Active Record relation, `relation.in_batches(...)`, for a database whose driver
  cannot stream a query, such as MySQL with `trilogy`: the columns that the relation selects, such as
  `job.upload(User.select(:id).in_batches(of: 10_000))`, read on the connection of the caller. Batches whose
  relation selects no columns raise `ArgumentError`, rather than upload every column.
- A job plugin runs its batch setup, such as defining a batch throttle or a slice callback, in a
  `rocket_job_batch_plugin` block, which runs in the job class once it includes `RocketJob::Batch`, so the plugin
  works whether a job includes it before or after `RocketJob::Batch`. `Transaction` and `ThrottleDependentJobs`
  use it.
- A category's `schema` is a Frictionless Table Schema, as a Hash, or the path or url of a JSON file,
  that IOStreams 3.0 uses to read each value of its records as its type, such as an `Integer`, a
  `BigDecimal` or a `Date`, and to write each value in the text form of its type, for every tabular
  format. It also gives the position of each field of a fixed width file, and `"header" => false`
  describes a file without a header row. It is set on the path that is uploaded, and validated when the
  category is saved, without reading a file that holds it.

  The schema also describes the columns of a file. Each column of the header row, or key of a JSON
  record, is matched to a field by its name or one of its `aliases`, whatever its case, spaces and
  punctuation, and the keys of each record are the names of the fields. Its `fieldsMatch` says which
  columns a file can have, and `"constraints" => {"required" => true}` which fields it must have. An
  uploaded header row that does not match raises `IOStreams::Errors::InvalidHeader`, and nothing is
  uploaded. Each slice of a file uploaded into an input category holds its header row, see below. An output
  category writes the names of the fields as its header row, and the fields of each result, in order.
- `upload` reads a file into an input category with a `format`, such as CSV, with or without a `schema`, with
  IOStreams, rather than splitting it into slices itself: the input is a store of slices, `IOStreams::Slice::Target`, which IOStreams copies the lines of the file to
  in slices of up to `slice_size` rows, after the header row, which it matches to
  the fields before any slice is uploaded, and each slice holds the header row of its file. So the category's
  `columns` are not set, and files whose columns are in another order can be uploaded into the same input category,
  one after another. With `validate_rows: true` IOStreams also reads each row while the file is uploaded, so
  that a file with a value that is not valid uploads nothing, but the slices hold the lines as they are, and a `date`
  reaches `perform` as a `Date`. A row that cannot be read fails its record, and a retry processes the slice again
  from that record. A worker of Rocket Job 7 fails such a slice,
  rather than processing no records, see the upgrade guide. The workers read each slice with the category's schema,
  or without one when it has none, so uploading a path that has another schema set on it raises `ArgumentError`. Assigning an Array of rows to the
  `records` of such a slice, such as a changed copy of them, keeps its header row and format.
  The lines that the block of `upload` writes for such a category are written to the same store, in the category's
  format, which a format of `:auto` is replaced with, as for a file: that of the `file_name:` of the upload, otherwise
  CSV. They are read after the header row read from the first lines, and a record of another kind than the first, such
  as a Hash after a line, raises `ArgumentError`. A line that holds a line ending is split into rows, as reading the file would split
  it. Each line is read as UTF-8: a line in another encoding is converted, the bytes of a binary line are read as
  UTF-8, and each character that is not valid in its line's encoding is removed, replaced or raises
  `IOStreams::Errors::InvalidEncoding`, as the category's `invalid_characters` says, see below. The error names the
  byte offset and line that reading the lines from a file would, counting the header row. Non-printable characters
  other than line endings are then removed from each row, or replaced with spaces in a fixed width format, as from
  a file, where v7 kept them. The lines written before the block breaks out are uploaded, as without a schema. Since the lines of a file are
  read in the category's format, the options of reading lines, such as `delimiter:`, raise `ArgumentError` for such a
  category.
- `CopyFileJob` converts the text of a file from its `source_encoding` to its `target_encoding`, such as
  `source_encoding: "Windows-1252"`, which copies a file that Excel saved on Windows as UTF-8. When only one
  is set, the other is UTF-8, and when neither is set the file is still copied byte for byte. The text is
  converted between the streams taken from the file names, so a `.gz` file is decompressed first, and
  compressed again. Previously a copy could only convert the text with an `encode` entry in
  `source_streams` or `target_streams`, which stopped the streams being taken from the file name, so a
  `.gz` file was no longer decompressed.
- Input and output categories have an `encoding`, such as `input_category format: :csv, encoding:
  "Windows-1252"`, the encoding of the text in their files. An uploaded file is converted from it to UTF-8,
  and a downloaded file is converted to it from UTF-8, such as `"ISO-8859-1"` or `"IBM037"` for a fixed
  width file for a mainframe. It is saved with the job, so it also applies when a worker uploads the
  category's file, as a `ConversionJob` does, and a Dirmon entry can set it for its files in its
  `properties`, such as `input_categories: [{name: "main", encoding: "Windows-1252"}]`. Previously the
  encoding could only be set on a path supplied to `upload` or `download`, which still takes its place,
  so the characters of such a file uploaded by file name were removed, or raised. The `encoding` must name
  one encoding of text that Ruby converts to and from UTF-8, so `"locale"`, `"BINARY"` and `"UTF-7"` are
  not valid, nor are `"UTF-16"` and `"UTF-32"`, which write a byte order mark in front of each slice:
  name their byte order instead, such as `"UTF-16LE"`. The same applies to a `CopyFileJob`'s encodings.
- An input category's `invalid_characters` sets what an upload does with each character that is not
  valid in the file's encoding: `:remove` it, `:replace` it with U+FFFD, or `:raise`
  `IOStreams::Errors::InvalidEncoding`, which names the line of the first one, and upload nothing. By
  default tabular formats, such as CSV, still remove them, while fixed width files and lines still raise.
  It also applies to the lines that the block of `upload` writes in the category's format, which v7 stored
  as they were, so that a character that is not valid UTF-8 raised once the slice was saved.
  A `replace:` set on the path supplied to `upload` is now used instead, where a tabular upload replaced
  it with its own.
- A Dirmon entry whose storage cannot be reached, such as an SFTP server that is restarting, is
  scanned again on the next run instead of failing, until its storage has been unavailable for longer
  than `RocketJob::DirmonEntry.max_unavailable_seconds`, an hour by default. Previously the first
  `IOStreams::Errors::Unavailable` failed the entry, so it stopped scanning until someone re-enabled
  it. Set `max_unavailable_seconds` to `0` to keep the previous behavior. On Ruby 3.3 and later, a host
  name that does not exist, such as a mistyped one, is not reported as unavailable, so it still fails the
  entry on the first scan.
- `RocketJob.path_display_name` returns a path or url to show, for example in Rocket Job Mission Control,
  without the user name, password or query of a url. A value that is not a valid path, or that needs a gem
  that is not installed, is shown as `(not a valid path)`.
- `RocketJob::DirmonEntry#pattern_display_name` and `#archive_directory_display_name` return the pattern
  and archive directory to show, see `RocketJob.path_display_name`. A remote pattern with characters that
  a url cannot hold, such as `sftp://host/in/*.{csv,txt}`, is shown as the directory it scans followed by
  the pattern within it. `#display_properties` returns its properties with the paths in them, as declared
  by its job class, shown without credentials.
- `RocketJob::Job#display_attributes` returns the attributes of a job to show, with each path or url field
  shown without its credentials. A field is a path when it is declared with `path: true`, such as the
  `source_url` and `target_url` of `CopyFileJob`, or has the type `IOStreams::Path`. `.path_fields` lists them.
  Declare with `path: true` the `upload_file_name` or `full_file_name` field of a simple job that Dirmon or an
  `UploadFileJob` hands a file to, since the path of the archived file can hold credentials.
  The `file_name` of each input and output category of a batch job is also shown without its credentials,
  and so are the paths in the `properties` of an `UploadFileJob`. `.display_properties` does the same for
  a hash of properties for a job class, such as those of a Dirmon entry.
- `CopyFileJob#display_attributes` also replaces the secrets in `source_args`, `target_args`,
  `source_streams` and `target_streams`, such as an SFTP password or a PGP passphrase, as decided by
  `IOStreams.redact_path_options` and `IOStreams.redact_stream_options`.
- A `CopyFileJob` checks its source and target when it is created, or when their url, arguments or
  streams change, by building each path, so a url that is not valid, or an argument or stream option that
  the path does not accept, such as a misspelled `passwrd:`, fails validation instead of failing the job
  when it runs. Encrypted arguments are not decrypted to check them. A value of the wrong type is reported
  without including it in the message, since it could be a secret.
- `RocketJob::DirmonEntry#replicate` returns a new, pending entry with the settings of an entry, such as
  its job class and properties, overridden by the supplied attributes. Only its name, pattern, job class,
  properties and archive directory are copied. Since the name and pattern must each be unique, the new
  entry is not valid until both are changed.
- In a Rails application that reloads its code, such as in development, `bundle exec rocketjob` reloads the code
  that changed, as `rails server` does, so that each worker runs the new code from the next job that it reads,
  without a restart. The server looks for changed files at most once a second, for all of its workers, rather than
  before every job, so a job that a worker reads up to a second after the server last finished looking, and
  reloading what changed, can still run the code from before a change. Rails still looks before each job that
  Active Job runs. Each worker reads a job and works on it in the Rails executor, as the jobs of Sidekiq and Active
  Job run, and after each reload the server loads the application's classes again before any worker reads a
  job.
- `RocketJob::Jobs::ReEncrypt::RelationalJob` no longer needs the `sync_attr` gem: it is defined whenever Active
  Record is loaded. Each job class finds the encrypted columns once, with its own connection.
  `.reset_encrypted_columns` forgets the columns that a job class found in the process, so that it finds them again.

### Fixes

- A slice of a batch job that includes `RocketJob::Plugins::Transaction`, which processes each slice in one transaction,
  is processed again from its first record once its transaction rolled back, such as when a record raised, and the
  results of that attempt replace those of the attempt that failed. Its retry resumed at the record that failed,
  although the transaction had rolled back what the records before it changed, so their changes were lost. A slice whose
  server died during its transaction is processed again from its first record too, while a slice that failed once its
  transaction committed, such as in an `after_slice` callback that runs outside the transaction, is not, also once a
  retry with no record left to process rolled back. With `RocketJob::Batch::Statistics`, the statistics of an attempt
  whose transaction rolled back are not counted, so that its retry does not count them twice. A slice that Rocket Job 7
  failed still resumes at the record that failed, since Rocket Job 7 did not save whether its transaction rolled back:
  see the upgrade guide.
- A slice that an `around_slice` callback left done by rescuing the exception of one of its records, such as the
  transaction of `RocketJob::Plugins::Transaction` rescues `ActiveRecord::Rollback`, processes none of its records
  again when it then fails, such as in an `after_slice` callback that runs outside that callback, and has no
  `failed_record`, as a slice that fails once every record is processed. It still pointed at the record that raised, so
  its retry processed that record and those after it, which the slice had skipped, and Mission Control showed that
  record as the one that failed. In a job that includes `RocketJob::Plugins::Transaction`, the retry of a slice whose
  transaction rolled back that way committed what the records from that one on changed, and added their output to that
  of the records before it, whose changes the transaction had rolled back, while the retry of a slice whose callback
  outside the transaction rescued the exception of a record, once the transaction rolled back, processed every record
  again. A slice that fails within its transaction after a callback within it rescued the exception of a record, such
  as in an `after_slice` callback within the transaction, or as it commits, still rolls back what its records changed,
  so its retry processes every record again. A callback that wraps the exception of a record and raises it again still
  fails the slice at that record.
- A Dirmon whitelist path that is an SFTP url with a user name, such as `sftp://acme@sftp.example.org/in`, or with a
  percent-encoded character, such as `my%20in`, admits the files within it. It compared the names as written with those
  of the files that IOStreams lists, without the user name and decoded, so Dirmon skipped every file that an entry found
  in it, with a warning that the file was not in any of the whitelisted paths. That warning shows each whitelisted path
  without its credentials, rather than with the password of a url. The user name of a whitelisted url is not compared,
  since the files that IOStreams lists have none: on a server that gives each user a root directory of its own,
  `sftp://acme@sftp.example.org/in` also admits the files in the `/in` of another user.
- An `UploadFileJob` that runs again for the same `job_id`, which Dirmon always sets, uploads its file only once. A
  run whose server was killed during the upload left the slices that it had written in the job's input, and the
  requeued run uploaded the whole file on top of them, so their records were processed twice: it now removes them
  first. A run after the job was saved, such as a retry from Mission Control, failed to save the job again on its
  duplicate id, and then dropped the input and output of the job that was already queued: it now completes, with a
  warning, without uploading the file again.
- An `UploadFileJob`, such as one that Dirmon queues for a file, passes the original file name to the `#upload` of the
  job only when it takes the `file_name:` keyword argument, as that of a batch job does, or any keyword argument.
  Dirmon always sets the original file name, so a job that is not a batch job, with `def upload(file_name)`, failed
  with `ArgumentError` for every file, after the file had been archived.
- An `UploadFileJob` for a job class that its server does not load fails with an `ArgumentError` that names the class,
  such as `Job MyJob must be defined and inherit from RocketJob::Job`, rather than with
  `undefined method 'from_properties' for nil`.
- `RocketJob::Jobs::HousekeepingJob` destroys zombie servers, and requeues their jobs, also when a retention fails, and
  a retention keeps a job whose class its server does not load, with a warning, since the slices of such a job cannot
  be found without its class. Such a job, such as one of another application in the same database, raised
  `Mongoid::Errors::UnknownModel`, which stopped the remaining retentions and the zombie cleanup, the only automatic
  recovery of the jobs of a server that died, on every run.
- The `queued_retention` of `RocketJob::Jobs::HousekeepingJob` destroys only the queued jobs that have been due for
  longer than the retention: a job without a `run_at` that was created before then, or one whose `run_at` is before
  then. It destroyed every queued job created before then, also a job that was not due yet, such as one waiting to be
  retried, or the next run of a monthly cron job, which ended its schedule.
- `RocketJob::Jobs::DirmonJob` fails a Dirmon entry whose storage cannot list its files, such as an `https://`
  pattern, or needs a gem that is not installed, such as `aws-sdk-s3` for an `s3://` pattern, and scans the other
  entries, as it does for any other error. It did not rescue the `NotImplementedError` and `LoadError` that IOStreams
  raises for them, so every run failed at that entry, which stayed enabled, and the entries after it were never
  scanned.
- `RocketJob::Jobs::ReEncrypt::RelationalJob` keeps a value that the application writes to a row after the job read
  it, rather than overwriting it with the old value, encrypted again: it updates each column only while it still holds
  the value that the job read, and logs each column whose value changed in between, which it skips, while it still
  encrypts the other columns of the row again. The database must be able to compare the column with that value:
  Oracle cannot for a `CLOB` or `NCLOB` column, nor SQL Server for a `text` or `ntext` column, so the job now fails
  its slices on such a column.
- `RocketJob::Jobs::ReEncrypt::RelationalJob` encrypts each value again with a random IV, and compressed, when its
  Symmetric Encryption header says that it was, rather than as `SymmetricEncryption.encrypt` does by default, which
  lost them: a value that was encrypted with a random IV, so that equal values differ, was encrypted again with the
  fixed IV of the cipher, and a compressed value was no longer compressed. A value that an authenticated cipher, such
  as Symmetric Encryption 5's `aes-256-gcm`, encrypted without a random IV, so that it can be queried, is encrypted
  again without one, although its header holds its IV, as the header of every value that such a cipher encrypts
  does: when the cipher that encrypted it returns the same value for it without a random IV.
- Any number of Dirmon entries can leave their name out, or blank, as Mission Control's form submits it: only a name
  that is set must be unique. A second entry without a name failed validation with "Name has already been taken".
- A Dirmon entry whose pattern is a url with a user name, such as `sftp://acme@host/archive/in/*.csv`, or with a
  percent-encoded character, such as `my%20in`, finds its files, and skips those in an absolute archive directory with
  a user name, such as `sftp://acme@host/in/done`. It compared the names as written with those of the files that
  IOStreams lists, without the user name and decoded, so it skipped every file of a pattern that starts within a
  directory named as its relative archive directory, such as `archive`, without a word, and started the job of each
  file in such an absolute archive directory again on every scan.
- A Dirmon entry with a relative archive directory that starts with `..`, such as `../archive`, and a recursive
  pattern, such as `in/**/*`, skips the files that it archived. It archives the file `in/east/orders.csv` in
  `in/archive`, where the pattern found it on the next scan, started its job again, and archived it again, forever.
- `RocketJob::Jobs::OnDemandJob` and `RocketJob::Jobs::OnDemandBatchJob` validate their code without running it, and
  name the syntax error and its line in the code, also for code whose last line is unfinished, or that has an `end`
  too many, rather than the `end` that the job adds after it. They loaded the code to validate it, so code that ends
  the method that it is loaded into, such as `end; File.delete(name); def again`, ran wherever the job was validated,
  such as when it was created or edited in Mission Control. An `OnDemandBatchJob` checks its `before_code` and `after_code` as they run,
  without a method around them, so code that only fails within a method, such as a class definition, is valid, and
  code that closes a method is not, as running it fails.
- `provider_job_id` returns the id of the Rocket Job job within the `perform` of an Active Job job that Rocket Job
  runs, as it does once the job is queued, and as Sidekiq and Solid Queue give it, rather than `nil`, since the
  adapter serializes the Active Job job before the Rocket Job job has an id.
- A slice whose `before_slice` callback fails, pauses or aborts its batch job, such as with `pause!`, goes back to the
  queue, so that the job processes it once it is resumed or retried. The `before_slice` callbacks after that one, and
  the `after_slice` callbacks, do not run, and in a job that includes `RocketJob::Plugins::Transaction` the transaction
  of the slice rolls back what its callbacks changed, since they run again once the slice is processed, where Active
  Record 7.2 and later committed it. The slice stayed `running` under the name of its worker, which went on to claim
  each other queued slice of the job the same way, running their `before_slice` callbacks, and since neither `resume!`
  nor `retry!` requeues a running slice, the job then stayed `running` until the server whose worker claimed them went
  away. The worker now stops working on the job once it is no longer running, and such a slice is not recorded in the
  `rocket_job.slice.duration` metric until it is processed. Such a slice, or a throttled one, goes back only while its
  worker still holds it, rather than also once another server requeued it and another worker claimed it, such as when it
  destroyed the server of the worker as a zombie.
- A batch job keeps the `retry` and `requeue` callbacks registered before it includes `RocketJob::Batch`, such as the
  `after_retry` callbacks of its parent class, or the `before_retry` callback of `RocketJob::Plugins::ProcessingWindow`
  when that plugin is included first, so that a job retried outside its processing window waits for the next one,
  rather than running at once. `RocketJob::Batch` replaced both events to change their transitions, which dropped
  their callbacks.
- `download` of a `:bz2` or `:encrypted_bz2` output category into an IO, such as a `StringIO`, writes into that IO.
  It raised "io_stream cannot be nil", or, once the category had a `file_name`, such as from an earlier download,
  overwrote that file and left the IO empty.
- `download` raises `ArgumentError`, before it writes anything, when the rows of an output category with
  `format: :auto` were written in another format than that of the file downloaded into. The rows are written while
  the job runs, in the format of the category's `file_name` at that time, otherwise CSV, and are downloaded as they
  were written, so that `download("out.psv")` wrote a PSV header row above CSV rows, and `download("out.json")` wrote
  CSV rows into a JSON file. The message names both formats, and says to set the output category's `file_name` before
  the job runs, or to download into a file of the format written. The category keeps the `file_name` it had. It also
  raises when the category's format was changed since its rows were written, and says to set the format back.
- `RocketJob::Batch::ThrottleWindows` throttles the slices of a job with only a secondary window outside that window,
  such as a job whose `primary_schedule` or `primary_duration` was cleared in Mission Control. It never throttled
  them, since it only looked at the secondary window outside the primary one. Slices are throttled outside every
  window that has both a schedule and a duration, and never without one.
- A batch throttle whose filter or description raises, such as a filter method of the job or a description Proc, or
  whose description cannot be saved, fails the slice that its worker still holds. The worker gave the slice back to the
  queue before it asked the throttle for its filter and description and saved the description, so another worker could
  claim the slice before the exception marked it failed, without a worker, while that worker processed it. The job could
  then fail as though only failed slices were left. Its filter and its description now see the slice as the throttle
  does: still running, and held by the worker.
- A throttle whose filter returns `nil` or `false` throttles nothing, as in Rocket Job 6: the job runs, or the batch
  job processes the slice, as though the throttle was not exceeded, and the throttles defined after it are not checked.
  Since 7.0.0 the worker raised `NoMethodError` for such a filter, which failed the job, or the slice of a batch job.
  The guides now describe `filter:`.
- The records that the block of `upload` writes before it breaks out with `break` are added to the job's
  `record_count`, as when the block ends. They were kept in the input without being counted, so that a job with no
  other upload, whose `record_count` stayed `nil`, never completed. `upload` still returns what `break` gives, as Ruby
  does.
- `RocketJob::Batch::Performance#run_test_case`, which `rocketjob_batch_perf` runs, raises unless a server is running,
  before it starts the test job, and reports as `servers` the running servers that processed it. It counted every
  server registered, also one paused, stopping or a zombie, so that without a running server it waited forever for a
  job that no worker processed.
- A server that starts under the name of a zombie server, one that was killed before it could remove itself and has
  since missed its last 4 heartbeats (`RocketJob::Server#zombie?`), such as one restarted in the same container or
  with the same `--name`, destroys it, which requeues its jobs, and starts. It exited at once with a duplicate key
  error (E11000) for as long as the document of the zombie was there, so a container crash-looped until housekeeping
  destroyed the zombie: forever with a single server, since that server runs the housekeeping. A server of the same
  name whose heartbeat is recent is never destroyed: the new server raises `ArgumentError`, which names the server
  and asks for a unique name, rather than the duplicate key error. A server that never finished starting, such as one
  killed as it started, which has no heartbeat, counts as a zombie once it was created that long ago, so
  housekeeping destroys it and a server of its name replaces it, where it stayed for good. Of the processes that destroy
  a zombie server, only the one that claims it requeues its jobs, which are requeued by its name, and its document keeps
  that name from a new server until they are requeued, so that another process that read the zombie before it was
  replaced, such as the housekeeping job of another server, or a second server of the same name that starts at the same
  time, does not requeue the jobs of the new server. A zombie server is claimed only while it is still a zombie, so that
  a server that refreshed its heartbeat once another process read it, such as once it reached the database again, is not
  destroyed while its workers are running its jobs, and a zombie server whose jobs could not be requeued, such as in a
  failover, is a zombie again once it has missed its heartbeats, so that its jobs are requeued later.
- A server that stops gracefully refreshes its heartbeat at least every 5 seconds while its workers finish their
  jobs. `RocketJob::WorkerPool#join` waited up to 5 seconds for each worker in turn, so while the workers finished one
  after another, each within 5 seconds of the one before, the heartbeat was not refreshed until the last one stopped:
  with 10 workers up to 50 seconds, which with the time since its last heartbeat could pass the 60 seconds after
  which other servers count it as a zombie, destroy it and requeue the jobs that its workers were still finishing.
- When an unexpected exception stops a server, such as a MongoDB error while it refreshes its heartbeat, the server
  stops its workers as a shutdown does, waiting for them to finish their jobs, and `rocketjob` exits with a failure
  status. While it waits, the server still acts on kill, thread dump and log level events, and only logs a failure to
  update its server, such as while MongoDB cannot be reached, so that `rocketjob` reports the exception that stopped
  it. `RocketJob::Supervisor#run` logged the exception and returned without stopping the workers, so the server was
  destroyed and its jobs requeued while its workers were still processing them, until the process exited and killed
  them, and `rocketjob` exited with status 0, so a process manager that restarts only a failed server, such as systemd
  with `Restart=on-failure`, left it down.
- A server is destroyed when it stops, which requeues its jobs, also while a job of a class that its process cannot
  load exists, such as a failed job of a removed class, which the housekeeping job keeps.
  `RocketJob::Job.requeue_dead_server` read every running, paused and failed job, and raised
  `Mongoid::Errors::UnknownModel` for such a job, so every graceful stop raised and left the server's document behind
  as a zombie, and the housekeeping job could not destroy zombie servers either. It now reads only the running jobs,
  the only ones that can be requeued, and skips, with a log entry, a job whose class cannot be loaded, as
  `RocketJob::ActiveWorker.all`, which Mission Control lists, now does too, where it raised as well.
- A worker that joins a running batch job after its `expires_at` processes its slices, where it destroyed the job,
  and with it the slices that other workers were processing. As `expires_at` says, only a job that has not started by
  then is destroyed, when a worker claims it from the queue.
- A worker skips the queued jobs of a class that its process cannot load, such as one that a release removed or
  renamed, and logs an error naming the class and the first such job, once for each class: the other jobs run, and
  the skipped ones wait for a server that has their class. Finding the next job raised
  `Mongoid::Errors::UnknownModel`, which ended the worker, and each worker that the supervisor started in its place,
  so no job that sorted after that one ran.
- A worker without work waits a random fraction of `RocketJob::Config.max_poll_seconds` before it polls again. It
  waited a whole number of seconds, 0 to 4 with the default of 5, and always 0 with a `max_poll_seconds` below a
  second, so that its workers polled MongoDB without a pause while there was no work.
- `RocketJob::Config.filter` leaves `RocketJob::Config.where_filter` as it was set. It added the `_type` condition of
  `include_filter` or `exclude_filter` to the `where_filter` Hash itself, so the condition stayed after either one
  changed, and a frozen `where_filter` raised `FrozenError` when the server started.
- The event listener of a server keeps running on a database that holds no event yet, such as a new one, where it
  ended without a word, since MongoDB ends a tailable cursor on an empty capped collection at once, and the server
  then never acted on a stop, pause, resume, kill, thread dump or log level event. It waits
  `RocketJob::Event.poll_interval` and tails the collection again. When two servers created the events collection at
  the same time, MongoDB raised `NamespaceExists` for one of them, which ended its listener: it now goes on, and makes
  the collection capped if the other process created it otherwise. The capped and the polling event listeners also go
  on after an error of the MongoDB driver other than a network error, a timeout or a failed operation, such as
  `Mongo::Error::NoServerAvailable` in a failover that outlasts the server selection timeout, which ended them, and
  wait `RocketJob::Event.poll_interval` before they try again: the capped listener tried again at once, over and over
  while an error lasted.
- The polling event listener (`RocketJob::Event.listener_strategy = :polling`, for AWS DocumentDB) delivers each
  event once. After a failed poll, such as in a failover, it delivered again every event since it started that was
  still retained, such as pause and resume events, and it skipped for good an event that another process published
  with an id that sorted before that of an event it had delivered, since the ids that processes give their events in
  the same second are not in order. It now reads the events by their `created_at`, and looks back
  `RocketJob::Event.poll_look_back_seconds`, a new setting, 10 by default, for an event that reached the collection
  after events created after it, skipping those that it delivered already.
- A change of `RocketJob::Event.event_retention_seconds` applies to the TTL index of the polling events, which kept
  the expiry that it was created with. The `RocketJob::Event` model no longer declares an index on `created_at`: when
  the indexes of the models were created before the polling listener started, such as by
  `rake db:mongoid:create_indexes`, that index, without an expiry, kept the TTL index from being created, so the
  events never expired, and in the other order creating the indexes raised. The polling listener now makes a TTL
  index of an index on `created_at` without an expiry.
- `rocketjob --name` names the server also in a Rails application that sets `config.rocket_job.server_name`, which
  replaced it, since Rails sets it while the application boots, after the command line was read. The name on the
  command line now wins, as its other options, such as `--workers`, do.
- A blank `--include`, `--exclude` or `--where` of `rocketjob`, such as `--exclude "$EXCLUDE"` in the command of a
  container with the variable unset, is ignored, as if it was not given. A blank `--exclude` excluded every job
  class, so the server started and never took a job, and a blank `--where` raised `JSON::ParserError`, so it did
  not start.
- `rocketjob --version` and `rocketjob --help` exit with status 0, where they exited with status 1.
- `rocketjob` without Rails stops as it starts when a gem of the Gemfile that it requires cannot be loaded, such as one
  whose native extension is missing. It ignored the `LoadError`, which Bundler versions before 2.6 raise as the gem
  raised it, so the server started without that gem, and without the gems after it in the Gemfile, and its jobs failed
  later, when they used one of them.
- When the output of a slice cannot be stored, such as output too large for a MongoDB document, or when the connection
  to MongoDB is lost, the retry of the slice processes again the records whose output was lost. Previously it resumed
  after them, at the record that raised, or once every record was processed, at the end of the slice, so the job could
  complete without their output. With several output categories, a retry that adds to the output of an earlier attempt
  adds those results a second time to each category that was stored before the one that failed.
- A slice that is processed again from its first record, such as after its server stopped, or lost its connection to
  MongoDB, before it saved the failure of the slice, replaces the output that the earlier attempt stored, and logs a
  warning. Previously the output of the retry was dropped, since the slice already had output, and the job lost the
  output of the records after those that the earlier attempt stored.
- A slice that fails saves only its failure, such as its state, exception, failure count and the record that failed,
  rather than its records too, which `#perform` may have changed in place, so its retry processes the records as they
  were uploaded, and a `before_slice` callback that removes records, such as a header line, removes the same records
  again. Previously the failure saved the records without those that the callback removed, so on the retry a callback
  that removes a record by its place removed another one, and a record was never processed. A record changed so that
  MongoDB cannot store it, such as text made binary, raised its encoding error as the failure was saved, which stopped
  that worker thread, and left the slice running, without its failure count.
- An upload that raises, such as when the block of `upload` raises, raises that error, rather than an error from
  storing the records written before it, such as one that MongoDB cannot store: it no longer stores those that it had
  not stored yet, which it removes anyway. The records written before the block breaks out early are still uploaded.
  A batch of slices that cannot be inserted raises that error, rather than a duplicate key error from inserting the
  batch again.
- `upload_slice` creates the index of the input collection that workers claim slices by, as `upload` does, so that a
  job whose input is uploaded only with `upload_slice` has it too.
- `upload` of a Range, such as `job.upload(1..10_000)`, raises `ArgumentError` before it uploads anything when the
  input category's `slice_size` is below 1. It never returned, uploading ranges without end.
- A slice of a `:bz2` or `:encrypted_bz2` output category can be read without its records, such as with
  `only(:state)`, and keeps its records when it is saved. Reading one raised `NoMethodError`.
- A record added with `<<` to a slice of a `:bz2` or `:encrypted_bz2` output category that was read back is
  compressed after the records that the slice holds, as another BZip2 stream. Previously those records were
  compressed again with it, so the slice could not be read when the output was downloaded.
- A Parquet file can be uploaded into an input category in a format, such as `:auto`, and checked with
  `input_contract_errors`. Previously IOStreams 3.0 raised `ArgumentError`, "#encoding cannot be used with the
  :parquet format, whose rows are not text", before reading it, since `Category::Input#upload_path` set the
  category's `encoding`, the cleaning of the text and the replacement of invalid characters on the path of every file,
  also of one whose rows are not text.
- A spreadsheet, such as `.xlsx`, is no longer read in the input category's `encoding`, nor written in the output
  category's, since IOStreams makes the CSV text of its cells in UTF-8 itself: a cell holding `Café` uploaded into a
  category with `encoding: "Windows-1252"` reached `#perform` as `CafÃ©`, without an error. `input_contract_errors`
  also reads a spreadsheet, where it raised `ArgumentError` for every one.
- A batch job that restarts, such as the next run of a scheduled job with `cron_after_start: false`, reads its own
  file in the format of its file name when its job class defines its input category with `format: :auto`. Previously
  it kept the format of the previous run's file, which an upload puts in place of `:auto`, so a `.json` file after a
  `.csv` file was read as CSV. A format set in place of `:auto`, such as `:psv` for a `.csv` file, is kept, but not
  one that is the format of the file name, such as `:csv` for a `.csv` file, which cannot be told apart from the
  format that an upload puts in place of `:auto`.
- A slice of an output category in a format, such as CSV, written by the `:bz2` or `:encrypted_bz2` serializer,
  completes when it is retried after one of its records failed, such as with `requeue_failed` or `retry!`: the rows of
  the retry are appended to those that the earlier attempt compressed. Previously every attempt raised
  `ArgumentError`, "cannot append rows in the :csv format to the lines that Rocket Job 7 wrote", since the compressed
  rows were taken for output that Rocket Job 7 wrote.
- The retry of a slice whose output Rocket Job 7 wrote in a format, in an output category that keeps nils
  (`nils: true`), raises `ArgumentError` at its first result, saying that its rows cannot be appended to the lines that
  Rocket Job 7 wrote, also when every result so far was nil. Previously it raised `NoMethodError`.
- A worker processes the records that Rocket Job 7 uploaded into an input category saved with `mode: :array`, such as
  those of a job that was running when its servers were upgraded, as it processes those of any other category.
  Previously each slice failed with `ArgumentError`, "mode: was removed in Rocket Job v8", for which only an upload is
  meant to raise.
- A worker reads the lines, Hashes and Arrays that Rocket Job 7 uploaded under a header row with a blank column, such
  as `name,,age`, leaving out the blank column and its values, as Rocket Job 7 did. Previously each slice failed with
  `ArgumentError`, saying that the input category holds columns that are not the header row of an uploaded file.
- An input category's `slice_size` must be an Integer greater than 0: saving the job raises
  `Mongoid::Errors::Validations` for any other value, and an upload of a file, of the records that a block writes, or
  of a query, into a job that is not saved yet raises `ArgumentError` that names the category for nil, 0 or a negative
  number, before anything is uploaded. Previously 0, or a negative number, was accepted, and then every upload of a
  file raised an `ArgumentError` about the store of slices.
- A job that includes `RocketJob::Plugins::ProcessingWindow`, and that a worker starts after its processing window has
  closed, is requeued to run at the start of the next window, as the warning that it logs says. It was requeued with
  the `run_at` that it had, nil or in the past, so every worker claimed, started and requeued it again at once, in a
  loop that lasted until the window opened, and kept jobs of the same or a lower priority from running. The first
  second of a window, such as 17:00:00 with `processing_schedule: "0 17 * * * UTC"`, is now inside it, where a job
  created or started in that second waited for the next window, a day later with a daily schedule.
- A job that includes `RocketJob::Plugins::ProcessingWindow` runs at the later of its `run_at` and now when that time
  is inside a processing window, and otherwise at the start of the next window after it. When the window was closed,
  creating or retrying the job set its `run_at` to the start of the next window also when it was later, such as one
  set days ahead, or the delay before a retry of `RocketJob::Plugins::Retry`, so the job ran sooner than it was asked
  to; while the window was open, a later `run_at` outside a window was kept, so the job started outside its window,
  only to be requeued. A job that a worker starts after its window has closed is requeued by the same rule.
  `#rocket_job_processing_window_active?` takes the time to check, by default now.
- A job that includes `RocketJob::Plugins::Cron`, and whose next scheduled instance cannot be created, such as when
  that instance is not valid after a change to the job class, keeps its `cron_schedule`, which it clears in the
  database before it creates the next instance, so that the chain of scheduled jobs no longer ends without a word.
  With the default `cron_after_start`, such a job fails as it starts, and once it is retried, such as from Mission
  Control, schedules the next instance as it starts again. With `cron_after_start` false, the job keeps its
  `cron_schedule` in the same way, and only a failed one schedules the next instance once it is retried: a completed
  or aborted job cannot be retried.
- `RocketJob::Plugins::Retry` leaves a job failed, and logs an error that says what is not valid, when it cannot retry
  the job since it is not valid, such as when `#perform` set a value that is not valid and then raised, or while
  another instance of a `RocketJob::Plugins::Singleton` job is queued, or when a `before_retry` callback raises
  `Mongoid::Errors::Validations`, such as for another document that is not valid, which it now logs, naming that
  document's class. The retry raised `Mongoid::Errors::Validations` before the failure was saved, so the job stayed
  `running` in MongoDB under the name of its worker, whose thread ended, and `perform_now` raised the validation error
  rather than the job's own exception. What a `before_retry` callback changed is saved with the failed job.
- A job's exception is saved with the state of the transition that sets or clears it, rather than as soon as it is
  assigned. So a `retry!` that is refused, such as while another instance of a `RocketJob::Plugins::Singleton` job is
  queued, no longer removes the exception of the failed job from the database, and `fail`, which does not save the
  job, or a `fail!` whose save fails, no longer saves the exception of a job that is still `running` in MongoDB. The
  job object of a refused `retry!` still has its exception cleared, as AASM keeps what the callbacks of a transition
  change, so reload the job before saving it again.
- `RocketJob::Job.pause_all` pauses each running job that can be paused, and leaves the others running. It raised
  `AASM::InvalidTransition` at the first running job that cannot be paused, such as a simple job, which is not
  `pausable` by default, so the running jobs after it were not paused.
- `field` of a job class defines a field without options, such as `field :notes`, as Mongoid's does, where it raised
  `ArgumentError`, and leaves the options that it is given unchanged. It removed those that Rocket Job handles, such
  as `class_attribute:`, and replaced the `default:`, so a Hash of options shared by two fields defined the second one
  without them, and with the default of the first, and a frozen Hash raised `FrozenError`.
- A field defined with `class_attribute: true` and a Proc default, such as
  `field :report_date, type: Date, default: -> { Date.today }, class_attribute: true`, evaluates the Proc in each job,
  as Mongoid evaluates the Proc default of any other field, also when a job class sets one, such as
  `self.report_date = -> { Date.today }`. A job got the Proc itself, which a String field held as `"#<Proc:...>"`,
  and a Date field as nil.
- A job's `as_json` takes the options that `to_json` and Rails' `render json:` pass it, such as `only:`, where
  `job.to_json(only: ["state"])` raised `ArgumentError`. It adds `seconds` and `duration`, which it always includes,
  to the `methods:` that it is given, and still adds `paused_at`, `aborted_at` or `failed_at` to the attributes of a
  paused, aborted or failed job.
- `counts_by_state` of a job class, such as `MyJob.counts_by_state`, counts only the jobs of that class and of its
  subclasses, also in its `:scheduled` and `:queued_now` counts, where it counted every job.
  `RocketJob::Job.counts_by_state`, which Mission Control shows, still counts every job.
- A continuable Active Job job (`ActiveJob::Continuable`, Active Job 8.1) runs all of its steps in one run where the
  application assigns the adapter as a class, as in
  `config.active_job.queue_adapter = ActiveJob::QueueAdapters::RocketJobAdapter`. Previously the class did not answer
  `stopping?`, which Active Job asks the adapter at each checkpoint, such as before each step after the first, so each
  run did one step, or advanced a step's cursor once, and queued a new job for the rest, and a step that called
  `checkpoint!` before it advanced its cursor failed with `NoMethodError` (undefined method `stopping?`).
- The example in `RocketJob::Railtie` sets `include_filter` and `exclude_filter` to regular expressions, and
  `where_filter` to a Hash, from the Strings that Secret Config holds, as `RocketJob::Config` expects them and as the
  `rocketjob` command builds them, and leaves a blank setting, such as an empty environment variable, unset.
  Previously it assigned the Strings: copied as written, a String `include_filter` matched only a job class named
  exactly as the setting, so the server ran no jobs, and a String `exclude_filter` or `where_filter` raised at the
  first poll of each worker (`$not argument must be a regex or an object`, or `ArgumentError`: "Argument must be a
  Hash"), which stopped every worker thread.
- A job that ran before, such as one that failed and was retried, and that is then paused while queued, resumes to
  `queued`. It went straight to `running`, as a job paused while it ran does, with no worker to run it, and stayed
  there. Pausing a queued job now clears its `started_at`, as `requeue` does. A job that v7 paused this way still
  resumes to `running`: see the upgrade guide.
- `bundle exec rocketjob` loads the Rails application as Rails does in production before its workers start, also
  where Rails' `config.eager_load` is false, such as in development: it runs the `before_eager_load` hooks, such as
  those of `config.before_eager_load`, loads every class in the eager load paths, such as `app/jobs`, and has each
  framework and engine in `config.eager_load_namespaces` load itself. There it can do so only once the application
  has initialized, so the hooks run after its `after_initialize` blocks, rather than before them. After each reload
  it loads the application's classes again. A worker could read a job whose class another worker was still loading, since Mongoid finds a
  subclass of `RocketJob::Job` as soon as its `class` statement starts, and run it without the rest of its body:
  without its `perform`, which raised `NotImplementedError`, or a batch job as a simple job. Nor does Rails' reloader
  unload every class any more when a server runs an Active Job job after a file has changed, while other workers run:
  the reload waits for them. A file that fails to load, in the application, its engines, or a gem with a Zeitwerk
  loader of its own, now stops the server from starting, in development too, as does a `before_eager_load` hook that
  raises.
- A server, `bundle exec rocketjob`, loads the Active Job adapter before the application's configuration runs, as
  other Rails processes do, such as `rails server`. Its CLI requires Rocket Job before it boots Rails, which loads
  Active Job, and Rocket Job added the adapter only when Active Job was already loaded, so with
  `config.active_job.queue_adapter = :rocket_job` loading `ActiveJob::Base` raised `NameError` in a server: it did not
  start where Rails eager loads, such as in production, and elsewhere each Active Job job that it ran failed. An
  instance of the adapter assigned in `config/application.rb`, as in
  `config.active_job.queue_adapter = ActiveJob::QueueAdapters::RocketJobAdapter.new`, raised `NameError` in a server
  as soon as the configuration ran. Rocket Job still does not load `ActiveJob::Base` itself.
- `RocketJob::Plugins::Retry` keeps the exception of a job that it retries also on its last retry, where it cleared
  it, since it counts the failure before it retries the job. A retry asked for, such as from Mission Control, clears
  the exception, also of a job that still had retries left, which kept it.
- The slices of a `:bz2` or `:encrypted_bz2` output category write their text through IOStreams, in the category's
  format and encoding, as IOStreams writes any other output file, such as ASCII for fixed width, where they encoded
  it themselves from an encoding worked out from the format.
- An Array record of `upload_slice`, or of the block of `upload`, in an input category without a format, reaches
  `#perform` as a whole, such as `["Jack", 21]`, where `#perform` received only its first value, since the worker
  spread it over the record and the numbers that it yields: a second and third value were taken as its line and
  record number, which a retry then resumed at. A one-value Array, such as `[42]`, now reaches `#perform` as the
  Array, where it was its value.
- `RocketJob::Jobs::ReEncrypt::RelationalJob` no longer fails every slice with a `FrozenError` on Active Record 8,
  whose `select_rows` returns frozen rows. It also quotes each value with the connection, rather than in double
  quotes, which PostgreSQL, and MySQL with `ANSI_QUOTES`, read as the name of a column, and quotes each column.
- A field of type `IOStreams::Path`, such as the `file_name` of a category, whose stored url IOStreams cannot make a
  path of, such as one whose scheme IOStreams does not know, returns it as stored, a String, rather than raising
  `ArgumentError` when it is read, so that a page of a web interface, such as Mission Control, that shows the job can
  still show it, see `RocketJob.path_display_name`. IOStreams still raises when it is used as a path, such as by an
  upload into a category of format `:auto` with such a file name. An `UploadFileJob` whose `upload_file_name` is set
  or changed to such a url is not valid, with a message on `upload_file_name`, rather than raising `ArgumentError`
  when it is validated. A saved one is not checked again, so that a job whose scheme only its servers register can
  still be saved elsewhere, such as when it is aborted.
- On JRuby, a duration of less than a second, such as how long an active worker has run a job, or the age of a server
  in `rocketjob --list`, is shown with the fractions of its milliseconds, such as `5.123ms`, as on MRI, rather than as
  a whole number of milliseconds, `5ms`.
- Removing a record from a slice of the rows of a file, such as with Mission Control, no longer renumbers the rows
  after it: the job and its logs name each row by the record number of the row in its file, which IOStreams keeps.
- A failed slice resumes at its failed record by the record's number, rather than by its place in the slice, so that
  removing a record before it, such as one already processed, with `delete_record` or Mission Control, before the
  job is retried no longer skips a record that was not processed. A slice saves the number in `processing_at_record`.
  A slice that Rocket Job 7 saved, which holds the place, is converted when it is read, and the next save keeps the
  number, so do not run Rocket Job 7 on it again. `processing_record_number` still answers the place of the record,
  such as for `replace_record`, but can no longer be set. `Slice#records_from` takes a record number, rather than a
  place in the slice, and starts at the first record that the slice still holds at or after it.
- A slice that fails once every record in it is processed, such as in an `after_slice` callback, is retried without
  processing its last record again, which added its result to the output a second time. Such a slice has no
  `failed_record`.

- `upload` of a Mongoid query reads the documents that Mongoid's own query of the criteria returns:
  - A query of a subclass uploads only the documents of that subclass and its own subclasses. Previously it also
    uploaded those of its parent class and its other subclasses, which share its collection, since it read the selector
    of the query without the `_type` that Mongoid adds.
  - A query from `with_collection` uploads the documents of the collection that it names, rather than of the default
    collection of its class.
  - A query that returns none, such as `Model.none`, uploads none. Previously it uploaded every document of the
    collection.
  - A field that `as:` aliases is uploaded by its alias, such as `columns: [:city]` for `field :c, as: :city`, and a
    dotted column by the field of the embedded document that it names, such as `columns: ["address.city"]`, or by an
    Array of the field of each document that `embeds_many` embeds. Previously both uploaded nil.
  - The columns replace a projection of the query that excludes fields, such as `without(:secret)`, which MongoDB
    rejected merged with the columns.
  - A query of embedded documents raises `ArgumentError`, since they are read within the documents that embed them.
  - The documents are still read outside any session or transaction of the caller, so that a large upload is not bound
    by the time limit of a transaction.
- `upload` of a range raises `ArgumentError` for an input category whose format reads the header row of a file, such
  as `format: :csv`, since its records are values rather than lines. Previously it was uploaded, and every slice
  failed when a worker parsed it. A query is uploaded in the format, after the names of its columns, see New features.
  In a format without a header row, such as JSON, `#perform` receives each range as a Hash,
  `{"first_id" => 1, "last_id" => 100}`, or with a schema, keyed by the names of its fields, in order, and `upload`
  raises for a range that the schema cannot read, such as one whose `fieldsMatch` is not `"exact"`. Without a schema,
  it raises `ArgumentError` in a format whose rows cannot be that Hash, as IOStreams says when it writes it: `:text`,
  whose rows are each one value, and Parquet, which needs a schema.
- `upload` of a Mongoid query leaves the query as it was. Previously it changed the fields that the query loads, so
  after `job.upload(criteria, columns: [:zip_code])`, `criteria.to_a` loaded only `_id` and `zip_code`.
- When an upload raises, only the slices that it stored are removed, so the slices of an earlier upload into the same
  input category, such as the first of two files, are kept. Previously the whole input collection was removed, while
  the job's `record_count` still counted the earlier records, so the job completed without processing them. The
  slices of an upload into an input collection that already holds slices record it in their `upload_id`.
- When the upload of a file raises, its input category keeps the file name and format it had. Previously the upload
  kept the file name, and the format that it replaced `:auto` with, so the next file uploaded into the category was
  read in the format of the one that failed.
- A slice whose records cannot be read, such as one encrypted with a key that the worker does not have, fails with
  that error when it is processed. Previously reading it raised as the worker claimed it, which stopped that worker
  thread, and left the slice running under its name until the server restarted.
- An upload of a tabular file that starts with blank lines, such as a CSV file, skips them and reads the header row
  after them, as IOStreams does. Previously the first blank line was taken as the header row, so the header row was
  uploaded as a record, and with a schema every slice then failed, since the header row had not been read.
- An input category with `format: :auto` uploads the first record of a JSON file. Previously it was dropped, as
  though it were a header row, so `record_count` was one short.
- A category accepts a `format` that the application registers with IOStreams after Rocket Job is loaded, see
  `IOStreams.tabular_formats`. Previously the formats were read when Rocket Job was loaded, so such a format failed
  validation.
- The Active Job adapter works with `config.active_job.queue_adapter = :rocket_job`, for which Active Job creates an
  instance of the adapter. Previously the adapter only had class methods, so `perform_later` raised `NoMethodError`.
  It now extends `ActiveJob::QueueAdapters::AbstractAdapter` when Active Job defines it, and its class methods
  still work, including `enqueue_after_transaction_commit?`, which Active Job 7.2 asks an adapter that is assigned
  as a class.
- `cron_singleton = false` allows another job with the same `cron_schedule` to be queued, as documented, and as the
  v6 upgrade guide prescribes to keep the behavior before v6. Previously the setting was ignored, so the second job
  failed validation.
- The `--name` option of the `rocketjob` command sets the name of the server. Previously it raised `NoMethodError`.
- The `--pidfile` option of the `rocketjob` command writes the id of the process. Previously the file was empty
  unless a gem that the application loaded had required Ruby's `English` library.
- A category reads and writes its records with a field that is set after it was first used, such as an output
  category's `schema` or `format`. Previously it kept using the values that it had when it first read or wrote a
  record, so for example the header row of a download did not change.
- A batch job in the `after` sub-state that a worker works on, such as one processed with `#perform_now`, runs its
  `after_batch` callbacks and completes. Previously the worker skipped them, so the job stayed running.
- A worker event, such as `RocketJob::Subscribers::Worker.publish(:stop, server_id: id.to_s, worker_id: 1)`,
  acts on the server whose id it names as a String too, as a server event does. Previously the id only matched
  when it was published as a `BSON::ObjectId`.
- A batch job class that defines an input or output category, such as `input_category name: :other`, no longer
  changes the categories of its parent class. Previously it added the category to, or replaced the category with
  the same name in, the parent class and its other subclasses too, which shared the list. So which categories a
  job of the parent class had, and their settings, such as `slice_size`, depended on which of its subclasses had
  been loaded.
- An exception raised while a batch job's slice is already failed is recorded on the slice. Previously it was lost,
  and the slice kept the exception of its first failure.
- `undefine_batch_throttle` in a subclass removes the throttle from that subclass only. Previously it also removed
  it from the parent class, and from every other subclass of the parent, since they shared the list of throttles.
- The jobs and slices of a server that died are requeued only when a worker on that server was processing them.
  Previously the server's name was matched as a prefix, so the server `host:12` also requeued the jobs and slices
  of `host:123`, which were still being processed, and `RocketJob::ActiveWorker.all("host:12")` listed its
  workers. Likewise the server `host` no longer requeues those of `host:2`. For a batch job that is processing its
  slices, `RocketJob::ActiveWorker.all("host:12")` lists the workers processing them on that server, where it listed
  those of every server, or none, depending on which worker started the job. The name of a server is also read back
  correctly from the names of its workers when it has no colon, such as `RocketJob::Config.server_name = "worker1"`,
  so `HousekeepingJob` no longer requeues the jobs that the workers of such a running server are processing.
- A category's `encoding`, and `CopyFileJob#source_encoding` and `#target_encoding`, can be `"UTF-8"`.
  Previously it was rejected as an encoding that Ruby cannot convert to and from UTF-8, since Ruby has no
  converter from UTF-8 to itself.
- An upload of records, such as with a block, or of a query, that holds text that is
  binary or not valid UTF-8 raises an error that names the number of the first such record, such as
  `Cannot upload record 4, since MongoDB only stores UTF-8 text: ...`. Previously the error from BSON did
  not say which record it was. Nothing is uploaded, as before. The lines that a block writes in a format,
  such as CSV, are read as UTF-8 instead, see `invalid_characters`.
- A worker that resumes a slice whose output is written by the `:bz2` or `:encrypted_bz2` serializer, such
  as after its server restarted, appends the records that it writes as another BZip2 stream. Previously
  the compressed records already in the output slice were compressed again with the new ones, so the
  slice could not be read when the output was downloaded.
- Downloading output written by the `:encrypted_bz2` serializer with a header line, such as CSV output,
  writes the header line. Previously it raised `NotImplementedError`.
- Dirmon processes a file on an SFTP server whose name is not ASCII, such as `café.csv`. Net::SFTP lists
  each name as binary, so the name that a scan recorded in the `DirmonJob` was read back as UTF-8, and
  never matched the name that the next scan found. The file was logged as found on every scan, and never
  processed.
- Dirmon processes a file whose name is not valid UTF-8, such as `café.csv` written in Latin-1 by a
  Windows program to a Linux file system, which IOStreams 3.0 lists. MongoDB only stores UTF-8, so the
  file is archived under its name with each such byte replaced by U+FFFD, after the job id as before, and
  the upload job's original file name and description show each such byte as `\xHH`. Dirmon also logs,
  and records in the `DirmonJob`, each file name as valid UTF-8.
- Dirmon skips a file whose directory is not writable by the current user, logging a warning, since the
  file cannot be moved to the archive directory. The check never ran, since IOStreams paths do not
  implement `writable?`, so such a file failed its Dirmon entry instead.
- A batch job that restarts, such as the next run of a scheduled job with `cron_after_start: false`, reads the
  header row of its own upload. Previously it kept the header row that the previous run's upload read, so the next
  file's header row was stored as a record, and its lines were read with the previous file's columns. A job saved by
  v7 keeps that header row, so the upload of its next run raises `ArgumentError` until it is cleared, see the upgrade
  guide.
- A Dirmon entry whose job class cannot receive a file, since it is not a batch job and has neither an
  `upload_file_name` nor a `full_file_name` field, is not valid, as the Dirmon guide says. Previously it
  was saved, then the first file that it found was archived, the `UploadFileJob` for it was rejected, so
  no job processed the file, and the entry failed. Dirmon also fails the entry, and leaves the file where
  it is, when its job class can no longer receive a file, such as after the class changed.
- Dirmon skips the files in an absolute `archive_directory` that is reached through a symbolic link, such
  as `/data/archive` when it links to `/mnt/storage`. A scan finds each file by its real path, which did
  not contain the archive directory as it was set, so the archived files were processed again.
- A job, or a batch job's slice, whose exception message is not valid UTF-8 is failed and saved, with each
  such byte shown as `\xHH`. Previously saving the failure raised `EncodingError`, which left the job, or
  the slice, `running` with no exception recorded until its server restarted, so a batch job never
  completed. Such a message comes, for example, from a `JSON::ParserError` for a response body that is not
  UTF-8. The same holds for a message in an encoding that ASCII is not part of, such as UTF-16LE, with a
  byte that is not valid in it. A message that is UTF-8 held as binary keeps its characters, where previously each character that is not ASCII was removed, so
  `José` was saved as `Jos`. The same applies to a Dirmon entry's exception.
- A `CopyFileJob` fetches its `secret_config_` arguments from Secret Config even when Symmetric Encryption
  is not loaded. Previously they were passed to IOStreams under their stored names, which failed the job.
  A source or target whose streams are `nil` copies without any streams, instead of raising `NoMethodError`.
- A tabular upload, such as CSV, uses the encoding set on the path, such as `encoding("Windows-1252:UTF-8")`.
  Previously it was always replaced with UTF-8, so the characters of a Windows-1252 file that are not
  ASCII were removed.
- An input category's `mode` of `:hash` validates the rows of a file in a format when it is uploaded, as
  `validate_rows: true` does. Since v6.0.0 `upload` read the file a line at a time unless `stream_mode` was
  supplied, and the category's `mode` only changed how the header row was read, so with `:hash` the workers
  raised `ArgumentError` because the header columns were not set.
- Hashes that Rocket Job 7 uploaded with `stream_mode: :hash`, or that `upload_slice` uploads, are no longer parsed
  again by the workers. Previously a worker tried to parse them again in the category's format, which raised for CSV.
- Non-printable characters in a fixed width upload, such as NUL padding, are replaced with spaces.
  Previously they were removed, which moved the columns after them, so the line raised
  `IOStreams::Errors::InvalidLineLength`.
- A quoted CSV value that contains a line break is uploaded as one record, whatever the file name.
  Previously, when the file name did not end in `.csv`, the line was split at the line break.
- Dirmon skips a file that is removed after a scan finds it, instead of failing its entry.
  Previously a local file that was removed while it was being checked or archived failed its entry
  with `Errno::ENOENT`, as did a file removed from S3 while it was being archived. Dirmon rescues
  `IOStreams::Errors::NotFound`, so this applies to every storage, now that IOStreams 3.0 raises it
  from `#size` for a missing S3, SFTP or HTTP file, where 2.x returned nil. A missing archive
  location, such as an S3 bucket that does not exist, still fails the entry.
- An `UploadFileJob` checks that its local file exists only when its `upload_file_name` is set or changed, not each
  time it is saved. Previously, once the file was moved or deleted, or when it was on a disk that only the servers
  that run the job can read, such as from Mission Control on another host, `abort!`, `retry!` and `pause!` raised
  `Mongoid::Errors::Validations`.
- Dirmon fails an entry, and leaves the file where it is, when its job class cannot be built from the entry's
  properties, such as a category that the job class does not define, which Rocket Job 7 saved without checking.
  Previously Dirmon archived the file first, then the `UploadFileJob` for it was rejected, so the file was left in
  the archive directory without a job to retry. `RocketJob::Jobs::UploadFileJob.job_errors` returns why an
  `UploadFileJob` with a job class name and properties would not be valid.
- `UploadFileJob#display_attributes` shows the `original_file_name` without its credentials, as 7.2 does, since a
  job saved by Rocket Job 7.1, or created or edited by hand, can hold the url of a file with its user name and
  password. It is declared with `path: true`.
- An `UploadFileJob` whose `job_class_name` is changed, such as to fix a failed job in Mission Control, validates
  its properties for the new job class, and starts a job of that class when it is retried in the same process.
  Previously it kept the job class that it had first read.

## [7.3.0] 2026-12-13

7.3 lists what to change in the database before upgrading to Rocket Job 8, and makes the changes that need no change of
code. It also runs on Semantic Logger 6, which Rocket Job 8 requires, as well as 5. It needs no other change from 7.2.
See [Upgrading to v7.3](https://rocketjob.reidmorrison.com/upgrading.html#upgrading-to-v73).

### New features

- `bin/rails rocket_job:upgrade:check`, or `RocketJob::Upgrade.report` from a console, lists what to change in the
  database before upgrading to Rocket Job 8, and changes nothing: the schema proposed for each category option that
  Rocket Job 8 removes, see `RocketJob::SchemaProposal`, each batch job whose categories Rocket Job 5 saved, each
  paused job that would resume to `running` with no worker to run it, and each class of Singleton jobs with a job
  running, queued or paused while another of the class or of its subclasses is too, since Rocket Job 8 counts a paused
  job as active.
- `bin/rails rocket_job:upgrade:apply`, or `RocketJob::Upgrade.apply` from a console, makes the changes that the check
  lists which need no change of code: it sets the schema proposal of each Dirmon entry, `UploadFileJob` and queued job
  in its properties or category, saves each batch job whose categories Rocket Job 5 saved, and unsets the `started_at`
  of each paused job that would resume to `running`. It shows each change, before and after, and makes them only with
  `CONFIRM=true` (`confirm: true`), or only those of the documents with the ids in `ONLY=<id>,<id>` (`only:`). A
  queued job or paused job is changed only while it is still in the state that it was read in.
- `RocketJob::SchemaProposal#apply` applies one proposal of a saved job, Dirmon entry or `UploadFileJob`, and
  `#apply(save: false)` shows its change without saving it.
- The schema proposals of a Dirmon entry or an `UploadFileJob` name each category in its properties that its job class
  does not define, also when it holds no deprecated option, since the job cannot be built from them.
- Runs on Semantic Logger 6, a pre-release until 6.0.0 is released, as well as on Semantic Logger 5, so that Semantic
  Logger, and in a Rails application Rails Semantic Logger, can be upgraded to 6 on their own before upgrading to Rocket
  Job 8, which requires Semantic Logger 6. While it is a pre-release, Bundler chooses it only when the Gemfile asks for
  it. On Semantic Logger 6, the metrics that Rocket Job records, such as `MyJob/perform` and `MyJob/slice`, keep their
  names. Once a metric appender is added, they are recorded whatever the log level, such as on a server started with
  `--log_level warn`, where Semantic Logger 5 recorded each only when its log entry was logged; the metric of a run, a
  slice or a batch callback that raises has the dimension `error.type`, the class name of the exception; and each is
  sent once per interval, rather than once per run or slice. In a Rails application without `rails_semantic_logger`, the
  `rocketjob` command names its version on Semantic Logger 6, `'~> 6.0.0.beta1'`, since without one Bundler can choose
  Rails Semantic Logger 5.3, which does not support Semantic Logger 6. See
  [Upgrade Semantic Logger to v6](https://rocketjob.reidmorrison.com/upgrading.html#upgrade-semantic-logger-to-v6).

### Fixes

- A failed slice that is retried resumes at the record that failed, and if that record fails again, the slice keeps it
  as the record that failed. Each retry moved the slice one record further on, so a record that failed twice was
  skipped by the next retry, and the job could complete without processing it. Mission Control showed the record after
  it as the one that failed, and a resumed record was given, as `rocket_job_record_number` and in its `record` log tag,
  the number of the record after it. A slice that failed more than once on an earlier version was saved one record on
  for each retry, and still is: before retrying one whose `failure_count` is above 1, check in Mission Control that
  its failed record is the one that its exception names, since the records before it are not processed again.
- A compressed or encrypted slice whose records were all removed, such as by deleting the last record of a failed slice
  in Mission Control, is read again as a slice without records. It raised `NoMethodError`, so the job's failed slices
  could no longer be listed, and a worker or a retry that read the slice failed.
- A failed slice whose records were all removed is completed when it is retried, rather than failing again with
  `NoMethodError`. One that holds records, but fewer than come before the record that failed, such as after records
  before it were removed in Mission Control, fails again with a message that says so, since which of its records were
  processed cannot be told.

## [7.2.0] 2026-11-17

7.2 prepares an application for Rocket Job 8. It reports a deprecation warning for each of the other options that
Rocket Job 8 removes, at the line of the application that uses it, and adds what replaces them. The deprecated options
keep working. See [Upgrading to v7.2](https://rocketjob.reidmorrison.com/upgrading.html#upgrading-to-v72).

### Changed

- A `CopyFileJob` checks its source and target when it is created, or when their url, arguments or
  streams change, by building each path, so a url that is not valid, an argument that the path does not
  accept, such as a misspelled `passwrd:`, or a stream that IOStreams does not know, fails validation instead
  of failing the job when it runs. The options of each stream are still checked when the job runs. Encrypted
  arguments are not decrypted, nor `secret_config_` arguments fetched, to check them, and each is checked under its
  name without that prefix, even in a process that does not load Symmetric Encryption or Secret Config, such as an
  application that only enqueues jobs, since the job runs on a server that does. A value of the wrong type is
  reported without including it in the message, since it could be a secret.

### New features

- An input category's `validate_rows`, and the `validate_rows:` option of `upload`, which Rocket Job 8 keeps: with
  `true`, each line of a file in the category's format is parsed while it is uploaded, so that a file with a line that
  cannot be read, or with a value that is not valid for its field in the schema, uploads nothing. The lines are still
  uploaded as they are, and the workers parse them. It needs a format, and validates the lines of a category without a
  schema too. A query, a range, or the block of `upload`, is not validated, and raises `ArgumentError` for
  `validate_rows: true`. When it is not set, a category with a schema in the `:hash` mode validates its lines, as in
  7.1. Servers running 7.0 or 7.1 cannot read `validate_rows`, so upgrade every server before giving any Dirmon entry
  or `UploadFileJob` one. `RocketJob::SchemaProposal` proposes it in place of `mode: :hash`.
- `upload` accepts a block with an Active Record relation or a Mongoid criteria, which returns the record to upload for
  each model or document, as a block passed to `upload_arel` or `upload_mongo_query` does, which Rocket Job 8
  removes. Previously it raised `ArgumentError`, as it still does with `columns:`, which the block replaces. It reports
  a deprecation warning, since Rocket Job 8 raises for a block passed with a query, see Deprecated.
- `RocketJob::SchemaProposal.report` proposes the schema that replaces the deprecated options of each category of the
  job classes that are loaded, the saved jobs that can still run, and the Dirmon entries and `UploadFileJob`s whose
  properties hold them, and changes nothing. Each proposal reads the files as the options did in 7.0, which is not
  always what they say: options that 7.0 never applied, such as `allowed_columns` for JSON records, are removed
  rather than described in the schema. It says what to check, such as a name that 7.0 cleansed without its non-ASCII
  letters, and what it cannot translate. `#dry_run` reads the first records of a recent file with the category as it
  is, and with the proposal, and lists what differs. A saved job, or an `UploadFileJob`, answers its own proposals
  with `#schema_proposals`, and a Dirmon entry with `RocketJob::DirmonEntry#schema_proposals`, such as for a page of a
  web interface; a job that has completed or was aborted answers none, since it cannot run again. What reading the
  categories raises, such as for a category option that the job class no longer has in the properties of a Dirmon
  entry or an `UploadFileJob`, is answered as one proposal with its `error`, rather than raised. See "Propose the
  schema of each category" in the upgrade guide.
- `RocketJob.path_display_name` returns a path or url to show, for example in Rocket Job Mission Control,
  without the user name, password or query of a url. A value that IOStreams cannot build a path from, such as an
  SFTP url with a non-ASCII letter or a `[` in its file name, or that needs a gem that is not installed, such as an
  S3 url in a process without the `aws-sdk-s3` gem, is shown as stored, unless it holds an `@` or a `?`, when it is
  shown as `(not a valid path)`, since its user name, password or query cannot be found to leave them out.
- `RocketJob::DirmonEntry#pattern_display_name` and `#archive_directory_display_name` return the pattern
  and archive directory to show, see `RocketJob.path_display_name`. A remote pattern with characters that
  a url cannot hold, such as `sftp://host/in/*.{csv,txt}`, is shown as the directory it scans followed by
  the pattern within it. `#display_properties` returns its properties with the paths in them, as declared
  by its job class, shown without credentials.
- `RocketJob::Job#display_attributes` returns the attributes of a job to show, with each path or url field
  shown without its credentials. A field is a path when it is declared with `path: true`, such as the
  `source_url` and `target_url` of `CopyFileJob`, and the `original_file_name` of `UploadFileJob`, or has the type
  `IOStreams::Path`. `.path_fields` lists them. Declare with `path: true` the `upload_file_name` or `full_file_name`
  field of a simple job that Dirmon or an `UploadFileJob` hands a file to, since the path of the archived file can
  hold credentials.
  The `file_name` of each input and output category of a batch job is also shown without its credentials,
  and so are the paths in the `properties` of an `UploadFileJob`. `.display_properties` does the same for
  a hash of properties for a job class, such as those of a Dirmon entry.
- `CopyFileJob#display_attributes` also replaces the secrets in `source_args`, `target_args`,
  `source_streams` and `target_streams`, such as an SFTP password or a PGP passphrase, as decided by
  `IOStreams.redact_path_options` and `IOStreams.redact_stream_options`.
- `RocketJob::DirmonEntry#replicate` returns a new, pending entry with the settings of an entry, such as
  its job class and properties, overridden by the supplied attributes. Only its name, pattern, job class,
  properties and archive directory are copied. Since the name and pattern must each be unique, the new
  entry is not valid until both are changed.
- `RocketJob::Job.display_properties`, `RocketJob::Jobs::UploadFileJob#display_attributes` and
  `RocketJob::Category::Base.display_properties` show the paths in the properties of a job, such as those that
  a Dirmon entry or an `UploadFileJob` holds, without credentials: each path field of the job class, and the
  `file_name` of each category, and its `schema` when that is the path or url of a JSON file.

### Deprecated

These still work as in 7.1, and are removed, or work differently, in Rocket Job 8. Rocket Job reports a Ruby
deprecation warning, at the line of the application, for each one that a job class defines a category with, that a
Dirmon entry or an `UploadFileJob` builds a job with, that is passed to `upload`, or that an upload of a query depends
on. The warnings are only reported while Ruby's deprecation warnings are on, such as in tests run by Minitest, so
production stays quiet. A job read back from the database does not report one. See the upgrade guide.

- An input category's `mode: :array`, and the `stream_mode: :array` of `upload`, which Rocket Job 8 removes. Use the
  default `:line` mode, in which each worker parses its lines, and `validate_rows: true` to also parse every line when
  the file is uploaded. A category without a format needs its format, or `format: :auto`, for the workers to read each
  line. A category with a schema already could not use them.
- An input category's `mode: :hash`, and the `stream_mode:` of `upload`, which Rocket Job 8 removes. `validate_rows`
  replaces them. A category without a format, which `stream_mode: :hash` read a file into Hashes for, needs
  `format: :auto` instead. Rocket Job 8 reads a saved `mode: :hash` in a category with a format as
  `validate_rows: true`, so remove it from a category without a schema, which it did not validate. Rocket Job 8
  raises `ArgumentError` whenever `stream_mode:` is passed, also as nil, whatever is uploaded, so 7.2 warns for it
  then too.
- The `on_first:` option of `upload`, which Rocket Job 8 removes. Rocket Job 8 raises `ArgumentError` whenever
  `on_first:` is passed, also as nil, whatever is uploaded, so 7.2 warns whenever it is passed. Rocket Job reads the
  header row itself, and the category's schema checks its columns. For a file without a header row, such as JSON or fixed width, the
  lambda was called with the first record, which was then not uploaded: to leave it out, upload with a block that
  writes the other lines instead.
- The options of `upload` that read the lines of a file: `delimiter:`, `buffer_size:` and `embedded_within:`. Rocket
  Job 8 reads the lines itself: IOStreams detects the line endings, `\r\n` or `\n`, and the input category's format,
  such as CSV, reads a quoted value that holds line breaks. Records separated by something else are written in the
  block of `upload` instead, such as with `IOStreams.path(file_name).each(:line, delimiter: "|")`. 7.2 reads such a
  quoted value in the format of the path that is uploaded, so before removing `embedded_within:`, give an IO, or a
  file whose name does not give its format, the format, such as `upload(IOStreams.stream(io).format(:csv))` or
  `upload(io, file_name: "people.csv")`.
- A block passed with a query, an Active Record relation or a Mongoid criteria, such as to `upload_arel`, which
  returns the record to upload for each model or document. Rocket Job 8 uploads the values of the columns of a query,
  and raises `ArgumentError` for a block: write the records in the block of `upload` instead, reading the query there.
- Uploading an Active Record relation that uses `includes`, `preload` or `eager_load`, which raises `ArgumentError` in
  Rocket Job 8. Write the records in the block of `upload` instead, which loads the associations, or join the tables
  to filter by them.
- Uploading a column, without a block, whose reader the model overrides, which uploads what the reader returns. Rocket
  Job 8 uploads the value that the column holds, as `pluck` returns it. While deprecation warnings are on, the upload
  compares the reader with `read_attribute` for each row until they differ, and names the model and the column, but
  not the values. `normalizes`, `enum`, `serialize` and `alias_attribute` give the same value both ways. To keep the
  reader's value, write the records in the block of `upload`, or apply its logic in `perform`.
- The batch job methods `upload_arel`, `upload_mongo_query`, `upload_integer_range` and
  `upload_integer_range_in_reverse_order`, deprecated since v6, which Rocket Job 8 removes. Call `upload` with the
  relation, the criteria or the range instead, such as `upload(User.where(country_code: "US"), columns: [:zip_code])`
  or `upload(1..1_000_000)`. A range is uploaded in the direction that it is written, so
  `upload(first..last)` uploads a range whose `last` is less than its `first` from its last id, where
  `upload_integer_range(first, last)` uploaded nothing.

### Fixes

- A second file uploaded into an input category with a schema, whose input already holds the records of a first file,
  raises `ArgumentError` when its header row reads its columns as other fields than the first file's, or in another
  order, and uploads nothing. Previously its header row replaced the first file's, so the workers read the records of
  both files by it, giving values to the wrong fields. A header row that the schema reads the same, such as one that
  differs only in case or spaces, is accepted. A header row that does not match the schema still raises
  `IOStreams::Errors::InvalidHeader`. Without a schema the second file's header row is still stored as a record, as in
  7.0. Rocket Job 8 reads each file by its own header row.
- An upload that fails, such as a file with a line that `validate_rows: true` cannot parse, into an input category that
  already holds the records of an earlier upload, removes only its own, and the category keeps the header row that the
  earlier records are read by. Previously it dropped the whole input, so the job lost the records of the earlier files
  too, and with a schema the category lost its header row. The slices of such a later upload hold the new `upload_id`
  field.
- An upload with `stream_mode: :hash` into a category with a format, such as CSV, reads the header row of the file, and
  uploads its lines, parsing each one first, as `validate_rows: true` does. 7.1 raised
  `IOStreams::Errors::TypeMismatch` for a file with a header row without a schema. For a file without a header row,
  such as JSON, in a category without a schema, it still accepts the options of `upload` that describe the columns of
  a file, such as `allowed_columns:`, which have no effect there, as in 7.1.
- `upload` raises `ArgumentError` for a `stream_mode:` other than `:line`, `:array` or `:hash`, such as `:hashes`, as
  7.1 did in a category without a schema. 7.1 read one as `:hash` in a category with a schema.
- A `CopyFileJob` fetches its `secret_config_` arguments from Secret Config even when Symmetric Encryption
  is not loaded. Previously, without Symmetric Encryption, every argument was passed to IOStreams under its stored
  name, so a `secret_config_` argument failed the job.
- A batch job class that defines an input or output category, such as `input_category name: :other`, no longer
  changes the categories of its parent class. Previously, once a class had defined a category, it shared its list of
  categories with its subclasses, so a subclass added its categories to that list, or replaced the category with the
  same name in it, such as one with another `slice_size`. A new job of the parent class, or of its other subclasses,
  then had those categories too, depending on which subclasses had been loaded. Now a class that defines a category
  holds its own copy of its parent's list with that category in it, and a class that defines none still uses its
  parent's list. So a category that a parent class defines after a subclass has defined one, such as in a reopened
  class, does not reach that subclass. A Dirmon entry or an `UploadFileJob` for the parent class whose properties name
  a category that only a subclass defines, which worked while that subclass was loaded, now raises `ArgumentError`
  when it builds the job, such as "Unknown Input Category: :other": define the category in the parent class, or use
  the subclass. A saved job keeps the categories that it was created with. `input_category` and `output_category` in a
  job class now return the category that they define, also for the first one, for which they returned the list.
- An upload into an input category with the `:fixed` format and no schema replaces each non-printable character of a
  line, such as NUL padding or a tab, with a space, so that the columns after it stay in place. Previously they were
  removed, so `"Ja\x00k 12345"` was read as `"Jak 12345"`: the values after it moved one character to the left, or
  the line raised `IOStreams::Errors::InvalidLineLength`. Each byte of a character that is not ASCII is still replaced
  with a space, other formats, such as CSV, still remove non-printable characters, and a category with a schema still
  reads each line as it is.
- The `UploadFileJob` that Dirmon creates for an SFTP or S3 file whose name holds a non-ASCII letter, or a character
  such as `[`, such as `sftp://host/in/données.csv.gz`, no longer fails with `URI::InvalidURIError` when it uploads
  the file into a batch job that reads its format from its name. Dirmon records the original file name of a file on
  a server as its url with its path percent-encoded, such as `sftp://host/in/donn%C3%A9es.csv.gz`, which IOStreams
  reads back as the same path. Previously 7.1 recorded the url unencoded, which IOStreams cannot parse, and read a
  `+`, a `%` followed by two hexadecimal digits, a `#` or a `?` in the name as another name. The encoding leaves the
  url of a file whose name holds only letters, digits and characters such as `-`, `_` and `.` as it is. A name with
  a space changes too, although 7.1 read it back correctly, such as `sftp://host/in/Daily Report.csv`, which is now
  `sftp://host/in/Daily%20Report.csv`. Such a name is shown percent-encoded, for example in Rocket Job Mission
  Control, and an application that reads the `original_file_name` of an `UploadFileJob`, the `file_name:` passed to
  `upload`, or the `file_name` of the category as a String, gets it percent-encoded. Its path, such as
  `input_category.file_name.path`, is the path of the file.
- A field of type `IOStreams::Path`, such as the `file_name` of a category, whose stored url IOStreams cannot parse,
  such as one set by an `UploadFileJob` that Rocket Job 7.1 created for the file above, returns it as stored, a
  String, rather than raising `URI::InvalidURIError` when it is read, so that it can still be read, such as for its
  extensions. IOStreams still raises when it is used as a path, such as with `IOStreams.new`, and a method of
  `IOStreams::Path`, such as `#path`, raises `NoMethodError` for it.
- A field of type `IOStreams::Path`, such as the `file_name` of a category or the `upload_file_name` of a batch job or
  an `UploadFileJob`, also returns its stored url as stored, a String, when its scheme needs a gem that the process
  does not load, such as an S3 url in a web process without `aws-sdk-s3`, or when IOStreams does not know its scheme.
  Previously reading it raised `LoadError` or `ArgumentError`, so that a page of a web interface, such as Mission
  Control, that shows the job failed, and `RocketJob::SchemaProposal.all` raised `LoadError` for such a job. An
  `UploadFileJob` whose `upload_file_name` is set or changed to a url whose scheme IOStreams does not know, such as a
  mistyped `s4://`, or that it cannot parse, is still not valid, with a message on `upload_file_name`, rather than raising `ArgumentError` when
  it is validated. A saved one is not checked again, so that a job whose scheme only its servers register can still
  be saved elsewhere, such as when it is aborted.
- An upload of a text file into an input category without a format, such as `job.upload("names.txt")`, stores its
  lines as UTF-8, keeping letters that are not ASCII, such as `José`, without the byte order mark that a UTF-8 file can
  start with. Previously IOStreams read the lines as binary, so the upload raised `Encoding::UndefinedConversionError`
  when it stored a line with such a letter, or a byte order mark, as 7.0 did, also for a gzipped file. Text that is
  not valid UTF-8 raises `IOStreams::Errors::InvalidEncoding`, which is an `Encoding::UndefinedConversionError`, naming
  its line, and uploads nothing, as with a schema. A text encoding set on the path that is uploaded, such as
  `IOStreams.path("names.txt").encoding("ISO-8859-1")`, is still used instead, while lines read as binary, also when
  the path asks for binary, are taken as UTF-8, since MongoDB stores them as UTF-8 text. A category with a format, the
  deprecated `stream_mode: :array` and `stream_mode: :hash`, the block of `upload`, and `upload_slice`, upload as
  before.

### Security

- Dirmon's log messages, the original file name that it records on each `UploadFileJob`, and its list
  of the files waiting to stabilize, no longer include the user name, password or query of a url, such
  as `sftp://user:password@host/file.csv`, and neither does the description of a `CopyFileJob`. Dirmon
  names a local file by its display name, see `IOStreams::Path#display_name`, and a file on a server, such as
  an SFTP or S3 file, by its url without them, with its path percent-encoded, see
  `RocketJob::DirmonEntry#file_display_name` and the fix below. A file that is waiting to stabilize when Dirmon is
  upgraded is picked up one scan later, since that list is now also keyed by the entry.

## [7.1.0] 2026-11-07

7.1 moves Rocket Job to IOStreams 2.2, which deprecates what IOStreams 3.0 removes. Rocket Job no longer uses any of it
itself, and a category's new `schema` replaces the category options that IOStreams 2.2 deprecates: `format_options`,
and the options that describe the columns of a file. Rocket Job reports a deprecation warning where an application
uses one of those, since IOStreams does not report those that a category passes to it. Apart from the changes and
fixes below, a job that does not use a schema reads and writes its files as in v7.0.

Upgrade one version at a time: move to 7.1, fix each deprecation warning that Rocket Job and IOStreams report, and only
then upgrade to the next version. See
[Upgrading to v7.1](https://rocketjob.reidmorrison.com/upgrading.html#upgrading-to-v71).

### Changed

- Require IOStreams 2.2, which adds the schemas that describe the files of a category, and reports deprecation
  warnings for what IOStreams 3.0 removes. Rocket Job 7.0 also runs on IOStreams 2.2 unchanged.
- An upload of a path whose streams the application set with `#stream`, such as
  `IOStreams.path("data").stream(:gz)`, into a category with a format reads the file. Previously the encode stream
  that removes non-printable characters was applied to the bytes as they are stored, before the other streams, so the
  upload raised, such as `Zlib::GzipFile::Error`, or read the wrong text.
- Rocket Job no longer uses what IOStreams 2.2 deprecates, so it reports no IOStreams deprecation warning of its own:
  tabular uploads remove non-printable characters with `#encoding` rather than `option(:encode)`, with the same
  results, `CopyFileJob` reads and writes a file as it is stored with `#raw` rather than `stream(:none)`, which its
  `source_streams` and `target_streams` still default to, and a category checks its `format` against
  `IOStreams.tabular_formats`.

### New features

- A category's `schema` describes its files for IOStreams: the columns of a file, the type of each field, and the
  width of each field of a fixed width file, as IOStreams 2.2's `#schema` does, see
  [Schema](https://iostreams.reidmorrison.com/formats.html#schema). It is a
  [Frictionless Table Schema](https://datapackage.org/standard/table-schema/), as a Hash, or as the path or url of a
  JSON file, which is read when the category is first used. It replaces the options that IOStreams 2.2 deprecates,
  which cannot be set with it: `format_options`, the `columns` of an output category, and the `allowed_columns`,
  `required_columns`, `skip_unknown` and `header_cleanser` of an input category. Records are read as typed values, such
  as an Integer, a BigDecimal or a Date, keyed by the names of the fields, and written in the text form of each type,
  for every tabular format. A category with a schema needs a `format`. Without a schema, files are read and written as
  before. See "Describing a file with a schema" in the batch guide.

  An input category with a schema matches the columns of a header row to the fields, and raises
  `IOStreams::Errors::InvalidHeader` during the upload for a header row that does not match. It reads the text of its
  files as UTF-8, keeping letters that are not ASCII, and raises `IOStreams::Errors::InvalidEncoding` for text that is
  not valid UTF-8. It uploads the lines of the file in the `:line` and `:hash` modes, which the workers parse, so that
  `perform` receives a `date` as a Date, and in `:hash` mode it also parses every line during the upload. It cannot
  use the `:array` mode. Its `columns` hold the header row of the file uploaded, as it is in the file, read again by
  each upload, such as that of a job scheduled again.

### Deprecated

These still work as in 7.0. IOStreams 2.2 deprecates them, and IOStreams 3.0 removes them. Rocket Job reports a Ruby
deprecation warning for each one: at the line of the application for one that a job class defines a category with, or
that is passed to `upload`, which IOStreams reports too, and without a line for one that a Dirmon entry or an
`UploadFileJob` builds a job with. The warnings are only reported while Ruby's deprecation warnings are on, such as in
tests run by Minitest, so production stays quiet. A job read back from the database does not report one. See the
upgrade guide.

- A category's `format_options`, replaced by its `schema`, which gives the width of each field of a fixed width file.
- The options that describe the columns of a file, replaced by the category's `schema`: an input category's
  `allowed_columns`, `required_columns`, `skip_unknown` and `header_cleanser`, and the `columns` of a file without a
  header row, or of an output category. The same options passed to `upload`, such as `allowed_columns:`, are
  deprecated too. With a schema, an input category's `columns` hold the header row read from the file, which is not
  deprecated.
- A header row without a schema whose columns are the same key once cleansed, such as `a` and `A`, since each record
  holds the value of only the last of them, and IOStreams 3.0 raises for them. Rocket Job reports it at the line that
  uploads the file. Rename the columns of the file, or describe them with the category's `schema`.

### Fixes

- An upload of a tabular file that starts with blank lines, such as a CSV file, skips them and reads the header row
  after them, as IOStreams does when it reads the header row itself. Previously the first blank line was taken as the
  header row, so the header row was uploaded as a record, and every slice then failed, since the job had no columns.
  The `on_first` lambda is called with the header row.
- An input category with `format: :auto` uploads the first record of a JSON or fixed width file. Previously it was
  dropped, as though it were a header row, since the upload checked for a header row before it took the format from
  the file name, so `record_count` was one short.
- An input category in the `:array` or `:hash` mode, without a schema, reads the header row of a file, such as a CSV
  file, and uploads its lines, as in the `:line` mode. Previously the upload raised, such as `NoMethodError`, in the
  `:array` mode, and in the `:hash` mode the header row was uploaded as a record, so every slice failed. Without a
  schema the mode does not change how a file is uploaded: `stream_mode: :array` or `stream_mode: :hash` on `upload`
  parses each line first.
- On Mongoid 8, a change to a category of a batch job read from the database is saved. Previously reading the job
  marked its whole `input_categories` as changed, so MongoDB rejected the save as a conflict, such as
  "Updating the path 'input_categories.0.schema' would create a conflict at 'input_categories'".

## [7.0.0] 2026-09-05

### Breaking changes

- Raise minimum dependency versions: Ruby 3.2 (was 2.7), Mongoid 8.1 (was 7.5),
  Semantic Logger 5.0 (was 4.7), Symmetric Encryption 4.6 (was 4.3), IOStreams 2.0
  (was 1.9). No Rocket Job API changes; upgrade these gems before installing v7.

### Fixes

- Fix a one-second (one poll interval) delay between regular jobs. After completing a
  non-batch job a worker waited the full `Config.max_poll_seconds` before polling again,
  so a full queue drained at one job per poll interval per worker instead of as fast as
  `#perform` allowed. Workers now poll again immediately when work was performed, and only
  wait the full interval when no job is found. A completed batch job is likewise no longer
  delayed. Regression introduced in v5.2.0 (the "Worker refactor").
- Fix batch-job dequeue write contention that made large batch jobs progressively slower
  as workers scaled (observed ~5x: 10M records 18.7s -> 98.8s). Every worker was
  re-stamping the one running job document on every poll and claiming slices sorted by
  the global-minimum `_id`, so MongoDB serialized and retried the colliding writes.
  Joining an already-running batch job is now a read-only query (slice concurrency is
  already coordinated per-slice), and slice claims no longer force a global sort, letting
  concurrent claims land on different documents.

### New features

- Support Mongoid 9.0 / 9.1 and ActiveRecord 8.1.
- Add a pluggable event listener strategy, including a `:polling` mode that lets the
  Event/Subscriber pub-sub mechanism run without a tailable capped collection. This
  enables Rocket Job's cross-process shutdown/pause/log-level signaling on MongoDB-
  compatible stores that don't support capped collections, such as AWS DocumentDB.
  Configurable via `RocketJob::Event.listener_strategy`, `RocketJob::Event.poll_interval`, and
  `RocketJob::Event.event_retention_seconds`.
- Capture the reason a job is throttled and surface it in Mission Control. Throttles can
  now declare a `description:` (String or Proc); the triggered description is persisted
  on new `throttled_by`/`throttled_at` fields on both simple and batch jobs, and cleared
  automatically once the job is no longer throttled.

### Documentation

- Rewrite the documentation site: landing page, installation, Programmer's Guide, Batch
  Guide, Architecture and Internals (formerly "Advanced"), Included Jobs, Dirmon, and
  Mission Control (Web UI) pages, plus a new Upgrading guide and a rewritten README.
- Move the documentation site to the shared `rm-docs-theme` (the look and feel now lives
  in that theme, not in this repo), after an initial cosmic theme revamp, plus a
  reorganization of the Mission Control screenshots.
- Move the documentation site to `https://rocketjob.reidmorrison.com` and point all
  sister-project links at their `*.reidmorrison.com` doc sites. Repository links now
  reference the `main` branch.
- Add pages addressing MongoDB adoption objections (licensing and fit) and positioning
  compression/encryption as reasons to choose Rocket Job.
- Document inspecting and editing batch slices from the console, and add an event
  listener settings reference table.
- Add `CLAUDE.md` and expand `CONTRIBUTING.md` with an architecture guide.

### Internal

- Enforce RuboCop in the default Rake task and CI, and apply autocorrections.
- Substantially expand test coverage across the worker pool, supervisor, subscribers,
  events, batch categories, batch IO, sliced input queries, Dirmon, and built-in jobs.
- Remove the unused `RactorWorker` placeholder.
- Add an in-process batch benchmark harness (`rocketjob_batch_perf`) covering throughput,
  micro, and dequeue-contention modes, and move performance results into
  `docs/architecture.md`.
- Modernize CI: update dependency setup, make the JRuby matrix entry non-blocking, and
  bump `actions/checkout` to v7.

## [6.3.2] 2026-01-24

- Release database connections back to the pool for Rails 7.2.

## [6.3.1] 2023-11-10

- Fix the spelling of a `priority` reference.

## [6.3.0] 2023-11-08

- Support Rails 7.1.
- Add a default priority of 30 for `CopyFileJob`.
- Rails 7: do not convert keys when calling `deep_symbolize_keys` on BSON.
- Fix a JDBC connection-closed issue.

## [6.2.0] 2023-07-31

- Support newer Mongoid versions and MongoDB 6.
- Refine retry delays.
- Fix `DirmonJob`.
- CI and documentation updates.

## [6.1.1] 2022-04-27

- Ruby 3.1 fixes.
- Update Appraisals.

## [6.1.0] 2021-11-04

- When a Dirmon entry raises an exception, move it to the failed state.

## [6.0.3] 2021-11-04

- Packaging fix release.

## [6.0.2] 2021-10-25

- Support Secret Config events.
- Initialize categories when accessed before initialization is complete.
- First cut of documentation for events in Rocket Job.

## [6.0.1] 2021-09-24

- Support Semantic Logger v5.
- Strip non-UTF-8 characters from exception messages.

## [6.0.0] 2021-08-25

### Breaking changes

- Batch input and output are now organized into first-class **Categories**
  (`RocketJob::Category::Input` / `Output`), each with its own serializer, file format,
  and slice collection, defined with a DSL (`input_category` / `output_category`).
  The legacy batch fields (`encrypt`, `compress`, `slice_size`, `collect_output`,
  `collect_nil_output`) and the standalone Tabular plugin attributes are migrated into
  categories; `collect_output` moved from regular jobs into batch jobs. See the v6 batch
  migration notes.
- Remove the deprecated Tabular plugin in favour of categories; Tabular rendering is now
  applied per output category after each `perform`. The Tabular plugins became an optional
  require.
- Remove the `Restart` plugin. `DirmonJob` is now a scheduled (cron) job rather than a
  restartable one.
- Switch batch categories to embedded Mongoid documents and migrate from BSON `Symbol`
  to `Mongoid::StringifiedSymbol`.
- Require Mongoid 7.1 or above.

### New features

- Support Ruby 3 (and add TruffleRuby to CI); initial support for Mongoid 7.3 / Rails 6.1.
- Compression is now used by default in batch jobs.
- Add Encrypted BZip2 output slices and support headers with binary output formats.
- `ThrottleDependentJobs` plugin to throttle jobs that depend on other jobs.
- Add `slice_batch_size` to upload small slices, and a single batch `upload` method.
- Handle very long file uploads by returning the database connection to the pool during
  upload; add an index to speed up the web UI.
- Make on-demand job attributes editable in Mission Control; add output-category helper
  methods for on-demand batch jobs.
- Support input and output categories in `DirmonEntry` and `UploadFileJob`; resume batch
  slices.

### Fixes

- Fix #22: the relation re-encryption job prevented non-Rails startup.
- Serialize `IOStreams::Path` as a string in YAML and Mongo.

### Internal

- Separate the thread worker from the base inline worker.
- Migrate CI to GitHub Actions.

## [5.4.1] 2020-12-09

- Fix batch jobs throttle overwriting the group job throttle.

## [5.4.0] 2020-12-08

- Support job throttling by named groups.
- Support multi-stream BZip2 format.
- Ruby 2.4 is no longer supported.

## [5.3.3] 2020-07-16

- Support fixed-width tabular input and output file formats.
- Fail a job when an exception is raised during `after_batch`, even when the job is invalid.
- Make the kill event take workers down hard sooner.
- Fix the cron timezone parser.
- Remove Mongoid deprecation warnings.

## [5.3.0] 2020-06-14

- Throttle batch job workers when outside of processing windows.
- Switch to `amazing_print`.
- Add contributing docs.

## [5.2.0] 2020-04-30

- Refactor throttles to be shared across regular and batch jobs, honouring inheritance.
- Allow a throttled batch job to be interrupted; reset the slice record number on retry.
- Drop Mongoid 5; support Mongoid 7.1 and the Mongo Ruby Driver v2.11.
- Worker refactor.
  - Note: this release introduced a one-poll-interval delay between regular jobs that was
    fixed in 6.4.0.

## [5.1.1] 2020-02-25

- Put the relational job under the correct namespace.

## [5.1.0] 2020-02-24

- Open source the Enterprise features: directly integrate encryption and compression of
  slices.
- Fix `pausable?` for regular jobs.

## [5.0.0] 2020-01-15

### Breaking changes

- Upgrade to IOStreams v1.
- New command-line arguments to start and stop servers.
- Refactor configuration; support Railtie configuration.

### New features

- Add a `CopyFileJob` to copy from any source to any destination using IOStreams, with more
  user-editable attributes.
- Add `OnDemandBatchTabularJob` and apply tabular encoding settings.
- Read from primary when critical.

### Fixes

- Fix `pausable` for regular jobs.
- Fix the filter after the re-check period.

## [4.2.0] 2019-08-19

- Clean up the input collection when an upload raises an exception.

## [4.1.1] 2019-07-01

- Allow `UploadFileJob` to take S3 URLs.
- Move batch index creation into the input writer class and avoid using `_type` in slice
  queries.
- Log the shutdown message at info level.

## [4.1.0] 2019-02-08

### New features

- Introduce a **Supervisor** to handle server and worker management, breaking the server
  code into smaller parts and a separate worker pool.
- Add publish/subscribe for immediate event notifications, including an event to kill
  servers or specific workers and the ability to subscribe to all events.
- Speed up shutdown by using an event semaphore.

## [4.0.0] 2018-11-13

### Breaking changes

- **Open source Rocket Job Pro** as the batch (`RocketJob::Batch`) feature set.

### New features

- Add Tabular support: input mode and type, multiple output categories, and carrying the
  header in the job.
- Add a `LowerPriority` plugin and a generalized on-demand job.
- `DirmonJob` now uses `UploadFileJob` to kick off jobs, setting the original file name.
- Support additional command-line filters.
- Log statistics as part of the completed and failed log messages when present.

## [3.4.3] 2017-09-18

- Fix housekeeping to use `completed_at` instead of `created_at`.

## [3.4.2] 2017-08-02

- Persist cron schedule clearance.

## [3.4.1] 2017-07-24

- Add `Job#sleeping?`.
- Add a missing `optparse` require.

## [3.4.0] 2017-07-13

- Allow cron jobs to fail and support adhoc runs.

## [3.3.4] 2017-06-29

- Allow a job to see when it will run next; recalculate `run_at` whenever `cron_schedule`
  changes.

## [3.3.3] 2017-06-13

- Rename the `#perform` metric name.

## [3.3.2] 2017-06-01

- Fix the retry plugin and the logger warning that occurred on restart.

## [3.3.1] 2017-05-09

- By default, jobs are not pausable.
- Exclude parent classes from the throttle count.
- Expose the Transaction plugin.

## [3.3.0] 2017-04-19

- Add a database Transaction plugin.
- Automatically clean up zombie workers.
- Use class attributes for the whitelist and archive directory variables.

## [3.2.1] 2017-04-06

- Add a missing require for the CLI.
- Rails (ActiveModel) 5.1 tests.

## [3.2.0] 2017-04-05

- Switch to named tags for job id and Dirmon entry id.
- Refactor restart to use a whitelist of attributes.
- Update the ActiveJob adapter for Rocket Job v3.

## [3.1.0] 2017-03-22

- Implement a job throttling framework (`throttle_filter_id`, `undefine_throttle`).
- Upgrade to AASM 4.12.

## [3.0.5] 2017-03-16

- Fix and rename `throttle_max_workers`.
- Fix intermittent test failures.

## [3.0.4] 2017-03-14

- Handle a nil `worker_name` from zombie workers.
- Use Appraisal to manage gemfiles.

## [3.0.3] 2017-03-02

- Handle a nil `worker_name`.

## [3.0.2] 2017-02-20

- Retry on restart so singletons can be removed from disk.
- Fix `ActiveWorker.requeue_zombies`.

## [3.0.1] 2017-02-03

- Also eager load the built-in jobs.

## [3.0.0] 2017-01-25

### Breaking changes

- **Switch from MongoMapper to Mongoid.** Jobs are now Mongoid documents.
- Separate `Worker` and `Server` into distinct classes and track jobs at the worker level,
  not just the server.
- Remove job arguments.

### New features

- Add `rocket_job_active_workers` and allow `ActiveWorker` to select on a server name.
- Limit which job classes a specific server can run; configurable `max_workers`.
- More configuration options at the command line.

## [2.1.3] 2016-08-01

- Replace `RESTART_EXCLUDES` with the class variable `rocket_job_restart_excludes`.

## [2.1.2] 2016-07-29

- Add `active_model/serializers/xml` as a dependency for ActiveModel v5.
- Change the hard-down log message level to warn.

## [2.1.1] 2016-07-13

- Add an ActiveJob adapter.
- Add a `Retry` plugin to automatically retry a job on failure.
- Add a housekeeping job and make `cron_schedule` editable in Mission Control.
- Only save changes to prevent overwriting changes made by other processes.

## [2.0.0] 2016-02-27

### Breaking changes

- Rename "Concerns" to **Plugins** and move job behaviour into plugins.
- Switch to Rails 3/4-style callbacks (`before_perform`, `after_perform`); deprecate the old
  inheritance-based callback mechanism. Support a single `perform` method and remove the
  `perform_method` attribute and backward-compatibility code.

### New features

- Add cron scheduling, processing windows, and a customized AASM that supports child classes
  changing the state machine.
- Add counts by state for Mission Control (jobs, workers, Dirmon entries).
- Allow restartable jobs to be destroyed and scheduled jobs to be paused.

## [1.3.0] 2015-09-25

- Allow a `before_perform` to fail a job; add `RocketJob::Job#work_now` to run a job inline.
- Add `Job.rocket_job_properties` to specify which properties are visible in Mission Control.
- Remove deprecated `sync_attr`.

## [1.2.1] 2015-09-15

- Make Dirmon entry file-name pattern matching case-insensitive.
- Fix `DirmonEntry` when the archive path does not exist.

## [1.2.0] 2015-09-10

- Support standalone configuration and apply defaults every time a job is created.
- Validate a job before processing during `#perform_now`.
- Fix Rails detection.

## [1.1.3] 2015-09-02

- Switch to Minitest specs.

## [1.1.2] 2015-08-27

- Fix worker zombie detection: only running workers can be zombies.
- Validate `DirmonEntry#perform_method` without raising an error.

## [1.1.1] 2015-08-25

- Allow `#fail` to take worker name and exception arguments.

## [1.1.0] 2015-08-20

- Major Dirmon refactor; add a job `Singleton` plugin that jobs can mix in.
- Add a requeue event so a dead worker's running jobs are re-queued, with callbacks for when
  a job is requeued after a worker dies.

## [1.0.0] 2015-07-30

- Add validations and a `name` to `DirmonEntry`.

## [0.9.1] 2015-07-22

- Make `duration` available for use in Mission Control.

## [0.9.0] 2015-07-21

- Rename `Server` to `Worker` and improve `#status`.

## [0.8.0] 2015-07-20

- Add `DirmonJob` to monitor directories for new files and start a job for each
  corresponding file.

## [0.7.0] 2015-07-13

- Initial public release of `rocketjob` (renamed from `rocket_job`).
- MongoDB-backed batch processing: stream records into a job and results out via slices,
  with compression and encryption for the streaming APIs (zip, gzip, encrypted, and
  user-definable formats).
- `bin/rocket_job` command-line interface for running servers.
- Pause, resume, and abort job state transitions; run jobs in the future with `run_at`.
- Separate input and output collections, reusable across multi-file patterns.

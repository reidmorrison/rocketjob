# Change Log

All notable changes to this project will be documented in this file.
This project adheres to [Semantic Versioning](http://semver.org/).

## [Unreleased]

### Fixes

- A batch throttle whose filter or description raises, such as a filter method of the job or a description Proc, or
  whose description cannot be saved, fails the slice that its worker still holds. Since 7.0.0, the worker gave the slice
  back to the queue before it asked the throttle for its filter and description and saved the description, so another
  worker could claim the slice before the exception marked it failed while that worker processed it. The job could then
  fail as though only failed slices were left. Its filter and its description now see the slice as the throttle does:
  still running, and held by the worker, as the filter did before 7.0.0.
- A throttle whose filter returns `nil` or `false` throttles nothing, as in Rocket Job 6: the job runs, or the batch
  job processes the slice, as though the throttle was not exceeded, and the throttles defined after it are not checked.
  Since 7.0.0 the worker raised `NoMethodError` for such a filter, which failed the job, or the slice of a batch job.
  The guides now describe `filter:`.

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
  Configurable via `RocketJob::Event.listener_strategy`, `Config.poll_interval`, and
  `Config.event_retention_seconds`.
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

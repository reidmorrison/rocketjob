---
layout: default
title: Upgrading Rocket Job
description: >-
  The upgrade steps that need code or data changes when moving between
  versions, for v8, v7.3, v7.2, v7.1, v6 and v3, and why to upgrade one version at a time.
---

**Contents**

* TOC
{:toc}

Release notes for every version are published in the
[GitHub Releases](https://github.com/reidmorrison/rocketjob/releases). This page collects the
upgrade steps that need code or data changes when moving between versions.

## Upgrade one version at a time

Upgrade through each version in turn, such as from v7.0 to v7.1, to v7.2, to v7.3, and then to v8,
rather than from v7.0 straight to v8. After each upgrade, fix every deprecation warning that it reports
before you upgrade to the next version:

1. Upgrade to the next version, following its section below.
2. Run your tests with Ruby's deprecation warnings on, see
   [Find the deprecated options that you use](#find-the-deprecated-options-that-you-use), and
   change what each warning reports, until none are left.
3. Change the saved documents that still hold a deprecated option, such as Dirmon entries, scheduled
   jobs and `UploadFileJob`s, since reading one back reports no warning, see
   [Propose the schema of each category](#propose-the-schema-of-each-category). From v7.3,
   `bin/rails rocket_job:upgrade:check` lists them, with everything else in the database to change
   before upgrading to v8, see
   [Check the database before upgrading to v8](#check-the-database-before-upgrading-to-v8), and
   `bin/rails rocket_job:upgrade:apply` makes the changes that need no change of code, see
   [Change the database before upgrading to v8](#change-the-database-before-upgrading-to-v8).
4. Deploy, stopping every server on the old version before any server starts on the new one, see
   [Deploying a new version](deployment.html#deploying-a-new-version), and only then upgrade to the
   next version.

A minor release, such as v7.1, adds what replaces the options that the next major release removes,
and deprecates them, so that each change can be made, and tested, while the old option still works.
The next major release, such as v8, then removes what was deprecated, so code that still uses it
stops working.

## Upgrading to v8

Upgrade to v7.1, then to v7.2, and then to v7.3, first, see [Upgrading to v7.1](#upgrading-to-v71),
[Upgrading to v7.2](#upgrading-to-v72) and [Upgrading to v7.3](#upgrading-to-v73). Fix every
deprecation warning that v7.1 and v7.2 report: v7.1 deprecates the category options that a schema
replaces, and v7.2 the other options that v8 removes. Then, on v7.3, change what its check lists in
the database, see [Check the database before upgrading to v8](#check-the-database-before-upgrading-to-v8).
v7.1 to v7.3 run on IOStreams 2.2 and Ruby 3.2, so those changes can be made, and tested, before v8
changes Ruby, IOStreams and how files are read.

Rocket Job v8 requires Ruby 3.3.1 or later: it requires IOStreams 3.0, which requires Ruby 3.3, and
Ruby 3.3.0 rejects some of Rocket Job's code. On JRuby that is JRuby 10.0 or later. Upgrade Ruby
before upgrading Rocket Job. It also requires Semantic Logger 6.0, which v7.3 runs on too, so
upgrade Semantic Logger first, on v7.3, see
[Semantic Logger v6 is required](#semantic-logger-v6-is-required).
It requires Symmetric Encryption 5.0, which is upgraded with Rocket Job, see
[Symmetric Encryption v5 is required](#symmetric-encryption-v5-is-required).

Upgrade every server that runs workers at the same time, rather than running v7 and v8 workers
together. A v7 worker reads the jobs that v8 saves, but ignores the options that v8 adds, such as a
category's `encoding`. A file that v8 uploads into an input category with a `format`, such
as CSV, is stored in slices that a v7 worker cannot read, so it fails each one, and they can be
retried once every worker runs v8.

### The deprecated category options are removed

v8 removes the category options that v7.1 and v7.2 deprecate, since a category's `schema` and
`validate_rows` replace them. Replace each one while v7 still reads it, as its upgrade steps describe:

* A category's `format_options`, the layout of a fixed width file, see
  [Replace format_options with a schema](#replace-format_options-with-a-schema). A category with
  `format: :fixed` needs a schema, which gives the width of each field, so without one IOStreams 3.0
  raises `ArgumentError` when the category reads or writes a record.
* An input category's `allowed_columns`, `required_columns`, `skip_unknown` and `header_cleanser`,
  the `columns` of a file without a header row, and an output category's `columns`, see
  [Replace the column options with a schema](#replace-the-column-options-with-a-schema). The same
  options supplied to `upload`, such as `allowed_columns:` or `cleanse_header:`, raise
  `ArgumentError`, and `Category::Input#cleanse_header!`, which cleansed the `columns`, is removed.
  A `:csv`, `:psv` or `:fixed` output category needs a schema, whose fields are the
  columns that it writes, in order.
* An input category's `mode`, and the `stream_mode:` of `upload`: `validate_rows` replaces
  `mode: :hash`, see
  [Replace the :hash mode with validate_rows](#replace-the-hash-mode-with-validate_rows), and
  `:array` has no replacement, see [Replace the :array upload mode](#replace-the-array-upload-mode).
  A file that v7 uploaded in the `:array` mode, whose slices hold an Array for each row, is still
  processed.

Code or a saved document that still sets one fails, naming the option, rather than reading or
writing the records of the category as though it were not set:

* A job class that defines a category with one raises `ArgumentError` when it is loaded.
* A Dirmon entry or an `UploadFileJob` whose properties hold one fails validation when it is saved,
  and one that was saved before raises `ArgumentError` when it builds its job, such as when Dirmon
  finds a file. A saved `mode: :hash` does not, since v8 reads it as `validate_rows: true`.
* A job saved before v8 whose category holds one, such as a scheduled job, raises `ArgumentError`
  when that category reads or writes its records, such as when its file is uploaded, or a worker
  processes one of its slices. For the `:array` mode only an upload raises, since the Arrays that v7
  uploaded are still processed, and the next run of a scheduled job with it is still created. A
  saved `mode: :hash` does not raise, since v8 reads it as `validate_rows: true`. A `mode` that v7
  did not accept either, such as `:hashes`, raises like `:array`.
* An input category's `columns` are not set by v8, since each slice of a file holds its header row.
  Uploading a file without a schema into a category saved with `columns`, such as those set for a
  file without a header row, raises `ArgumentError`, rather than reading the file by them. So does
  reading the records of a category saved with columns that reading them as a header row would
  change, such as columns that were not cleansed, see
  [Each slice holds the header row of its file](#each-slice-holds-the-header-row-of-its-file).

An option that is blank, or at its default, is ignored, such as a blank `format_options`, or
`skip_unknown: false`, `header_cleanser: :default` and `mode: :line`, which Rocket Job 7 saved with
every input category, and which Mission Control can save in the properties of a Dirmon entry. Any other value
fails, even where Rocket Job 7 did not apply it, such as `skip_unknown: true` without
`allowed_columns`.

v8 reports no deprecation warnings, and has no `RocketJob::SchemaProposal`, which v7.2 adds for the
move to v8. So find the deprecated options with v7.2, before upgrading: its deprecation warnings name
each line of code that uses one, see
[Find the deprecated options that you use](#find-the-deprecated-options-that-you-use), and
`RocketJob::SchemaProposal.report` lists each saved job, Dirmon entry and `UploadFileJob` that holds
one, with the schema that replaces it, see
[Propose the schema of each category](#propose-the-schema-of-each-category).

### A header row is cleansed as IOStreams 3.0 cleanses it

Without a schema, the columns of a header row are cleansed as IOStreams 3.0 cleanses them, which keeps
the letters and digits that are not ASCII, and treats whitespace that is not ASCII, such as a no-break
space, as a space. So the column `Prénom` is `prénom`, where it was `prnom`, which changes the keys of
the records that `#perform` receives. With a schema, the keys of each record are the names of its
fields, which the columns are matched to whatever their case, spaces and punctuation.

### Each slice holds the header row of its file

v7 kept the header row that `upload` read from a file without a schema in the input category's
`columns`, and its workers read each line by it. v8 uploads every file in a `format`, such as CSV,
in slices that each hold the header row of the file, as it is in the file, and its format, as it
does with a schema, see [More than one file](batch.html#more-than-one-file). `#perform` receives the
same Hash for each line, so most jobs need no change, but:

* A row of a delimited format, such as CSV or PSV, whose values are all blank, such as `,`, gives
  `#perform` nil, with or without `validate_rows`, where v7 gave a Hash of nils.
* A second file with a header row can be uploaded into the same input category, in any mode, and its
  lines are read by its own header row. v7 stored the second file's header row as a record, and read
  its lines with the first file's columns.
* A file in a format is uploaded as its lines in every mode, see
  [Replace the :hash mode with validate_rows](#replace-the-hash-mode-with-validate_rows).
* The block of `upload` writes the lines of a file into a category with a format: its header row
  first, when the file has one, then its rows. As its first record says, it can instead write a Hash
  for each record, or an Array of the values of each row, after the Array of its header row, or, with
  a schema, of the values of its fields in order. Hashes and Arrays are held as they are, as in the
  `:hash` and `:array` formats, and read by the category's schema. A record of another kind than the
  first, such as a Hash after a line, raises `ArgumentError`. The `:hash` format, whose rows are Ruby
  objects, and formats whose rows are not lines, such as Parquet, still upload each record. In the
  `:hash` and `:array` formats, and for the Hashes and Arrays that the block writes into a category in
  another format, `#perform` receives a `Date` as a `Date`, where v7 gave a `Time`, a Symbol as a String,
  also in an Array or as the key of a nested Hash, and a `Time` with its offset. A schema casts its values
  when it is uploaded, and each slice keeps the schema, so `#perform` receives each value as the type
  of its field, such as a date as a `Date` and a duration as an `ActiveSupport::Duration`, and
  receives a record whose values are all blank too. In the
  `:array` format without a schema, the first Array that the block writes is the header row, by
  which `#perform` receives each row after it as a Hash, where v7 uploaded it as a record. With a
  schema, each Array holds the values of its fields, in order.
* A spreadsheet, such as `.xlsx`, uploaded into a category without a format is still uploaded as
  the CSV text of each row, header row included, as v7 did, but a cell that holds a line break now
  stays in its row, where v7 split it into two records. Give the category a format, such as
  `:auto`, so that `#perform` receives each row as a Hash. With or without a format, a cell is read
  as the text that it shows: a number as `1001` rather than `1001.0`, and a date as `2020-01-02`
  rather than `2020-01-02 00:00:00 -0500`.
* An Active Record or Mongoid query uploaded into a category with a format, such as CSV or JSON, is
  uploaded in that format, after the names of its columns, so `#perform` receives each row as a
  Hash, where v7 raised `ArgumentError` in a format with a header row. Without a format a Mongoid
  query is uploaded as before, and so is an Active Record query, except that `#perform` receives a
  date column as a `Date`, where v7 gave a `Time`.
* The lines that the block of `upload` writes into such a category are read as UTF-8, and each
  character that is not valid in its line's encoding is handled as the category's `invalid_characters`
  says. So by default CSV and the other tabular formats remove it, as they do from a file, where v7
  raised once it saved the slice. Set `invalid_characters: :raise` to fail the upload instead, with
  `IOStreams::Errors::InvalidEncoding`, which names its line. The bytes of a binary line are read as
  UTF-8, where v7 raised for one that is not ASCII. Non-printable characters other than line endings,
  such as a tab or an escape code, are removed as from a file, or replaced with spaces in a fixed width
  format, where v7 kept them.
* The lines of a file in a format with a header row, such as CSV, that `upload_slice` uploads after
  `upload` uploaded a file are not read by its header row, which the category no longer keeps, so a
  worker raises `ArgumentError` for them. Write them to the block of `upload` instead, after the
  header row. Hashes, and the lines of a format without a header row, such as JSON, are still read.
* The records of a slice that v7 uploaded, or that `upload_slice` uploads into a category with a
  format, are read by IOStreams together, as the rows of a file are, rather than one at a time, so
  they must all be of one kind, such as all lines or all Hashes. An Array with more values than the
  columns that v7 uploaded raises `IOStreams::Errors::InvalidHeader`, where v7 dropped its extra
  values, as does a Hash that holds none of the columns, where v7 read it as `{}`.
  `Category::Input#tabular` and `#parse_record` are removed: `#parse` still parses one record.
* A slice of an input category holds an `IOStreams::Slice` of rows, rather than an Array, for code
  that reads the records of a slice itself, such as Mission Control, whatever was uploaded, apart from
  the slices that `upload_slice` uploads, and those of the block of `upload` in a category without a
  format, which hold an Array, as in v7. A worker of v7 fails each slice that holds an
  `IOStreams::Slice`. An `IOStreams::Slice` is not an Array, so read the records through the slice
  itself, such as with `slice.each` or `slice.to_a`, and change them with `slice.replace_record` and
  `slice.delete_record`, which keep the line and record number of each row in its file.
* The next run of a batch job that `RocketJob::Plugins::Cron` creates after the job uploaded its
  file, such as one with `cron_after_start: false`, whose next run is created when it completes or
  fails, reads the header row of its own upload. v7 copied the header row that the upload read into
  the next run, so each later run stored its file's header row as a record. A job saved by v7 does
  not record that its columns came from a file, so the upload of its next run raises `ArgumentError`
  rather than reading the file by them. Clear them once after upgrading, for each such scheduled job
  class, and again once the jobs of that class that were running when you upgraded have finished,
  since their next runs are copied from them:

  ~~~ruby
  MyScheduledJob.where(:state.in => %w[queued paused]).each do |job|
    job.input_categories.each do |category|
      category.columns = nil
    end
    job.save!
  end
  ~~~

### Replace the :hash mode with validate_rows

An input category's `validate_rows: true` replaces its `mode: :hash`, and the `validate_rows:` of
`upload` replaces its `stream_mode:`. Each line of a file in the category's format is parsed while the
file is uploaded, so that a file with a line that cannot be read is rejected, and nothing is
uploaded, before processing starts. The slices hold the lines, as they do without it, rather than the
Hashes that v7 uploaded, and `#perform` receives the same Hash for each line, apart from a row
whose values are all blank, see
[Each slice holds the header row of its file](#each-slice-holds-the-header-row-of-its-file):

~~~ruby
# Before
input_category format: :csv, mode: :hash
job.upload("people.csv", stream_mode: :hash)

# After
input_category format: :csv, validate_rows: true
job.upload("people.csv", validate_rows: true)
~~~

* v8 reads a job, a Dirmon entry or an `UploadFileJob` that v7 saved with `mode: :hash`, such as a
  scheduled job, as `validate_rows: true` when its category has a format, unless `validate_rows` was
  set too, which then applies. The format of a Dirmon entry's or an `UploadFileJob`'s category is the
  one in its properties, otherwise the one that its job class defines. With a schema that is what
  `mode: :hash` did, so it need not change. Without a schema v7 did not validate the lines, so a file
  with a line that cannot be read is now rejected: set `validate_rows: false` to keep uploading it.
  Without a format `mode: :hash` had no effect, as in v7.0, so it is dropped, as is `mode: :line`.
* The next time v8 saves such a job, entry or `UploadFileJob`, such as when a job runs, or Mission
  Control edits it, it saves `validate_rows` in place of `mode`, so that Mission Control shows it, and
  it can be changed like any other setting. The next run of a scheduled job is saved with it.
* A job class that still sets `mode: :hash` raises `ArgumentError`, and a Dirmon entry or an
  `UploadFileJob` that is created with it fails validation, as for the other removed options, see
  [The deprecated category options are removed](#the-deprecated-category-options-are-removed). v7.2
  reports a deprecation warning for it, see
  [Replace the :hash mode and stream_mode](#replace-the-hash-mode-and-stream_mode).
* `stream_mode:` raises `ArgumentError`, with any value, since `validate_rows:` replaces it.
* `stream_mode: :hash` read a file into a category without a format as Hashes, in the format of its
  file name. Set the category's `format: :auto` instead, which reads a file in the format of its file
  name, otherwise CSV, so that `#perform` receives the same Hashes, apart from the columns of a
  header row that IOStreams 3.0 cleanses differently, see
  [A header row is cleansed as IOStreams 3.0 cleanses it](#a-header-row-is-cleansed-as-iostreams-30-cleanses-it).
  A `.text` file is read in the `:text` format, which gives `#perform` each line as a String, where
  v7 read it as CSV. Other file names that give no format, and a file without an extension, are
  still read as CSV.
  `validate_rows: true` needs a format, and raises `ArgumentError` without one.
* `validate_rows:` applies to a file, and the lines that the block of `upload` writes. A query or a
  range uploads values rather than rows, so `upload` raises `ArgumentError` for `validate_rows: true`
  with one, and the category's `validate_rows` does not apply to it.

### An Active Record query is streamed

`upload` reads an Active Record relation with IOStreams 3.0, as one query that the database
streams, rather than with `find_each`, which built a model for each row, see
[Active Record queries](batch.html#active-record-queries):

* The rows are uploaded in the order of the relation, and within its limit. v7 uploaded them in the
  order of their ids, so `User.order(created_at: :desc).limit(100)` uploaded the first 100 users by
  id, rather than the 100 most recent.
* Each column is read as `pluck` reads it, which is the value that the column holds, as its
  attribute casts it. A reader that the model overrides is not called, so
  `def name = super.upcase` no longer changes what is uploaded. Do what the reader did in
  `#perform` instead, or in the query.
* The query is read on a connection of its own, so it uploads only the rows that were committed.
  v7 also uploaded the rows that an open transaction of the caller wrote: upload them once that
  transaction commits. The pool of the model needs a connection free besides the one of the caller,
  for each thread that uploads at the same time, otherwise `upload` raises
  `ActiveRecord::ConnectionTimeoutError`, such as within a transaction, or in a job that includes
  `RocketJob::Plugins::Transaction`.
* The query stays open until every row is uploaded, where `find_each` ran a short query for each
  batch. For a very large table, a query held open for hours holds back vacuum on PostgreSQL and
  makes a change to the table, such as `ALTER TABLE`, wait for it: upload the batches of the
  relation instead, see below.
* It needs Active Record 7.2 or later, both for a relation and for its batches, and raises
  `ArgumentError` for an earlier version: upgrade Active Record, or write the records in a block of
  `upload`, see below.
* It needs a database whose driver streams a query: PostgreSQL,
  MySQL with `mysql2`, or SQLite with `sqlite3`, or any of the three on JRuby with the adapters of
  AR-JDBC. Any other raises `ArgumentError`, such as MySQL with `trilogy`, or SQL Server: upload the
  batches of the relation instead, selecting
  the columns to upload before `in_batches`, without which they raise `ArgumentError`:

  ~~~ruby
  # Before
  job.upload(User.where(country_code: "US"), columns: %i[user_name zip_code])

  # After
  job.upload(User.where(country_code: "US").select(:user_name, :zip_code).in_batches)
  ~~~
* A relation that loads associations with `includes`, `preload` or `eager_load` raises
  `ArgumentError`, since no models are built. Join their tables with `joins` instead.

### Output in a format is written by IOStreams

IOStreams writes the results of each slice into an output category with a `format`, such as CSV, by
the category's schema, and the download writes the header row once, rather than the category
rendering each result as a line:

* `#perform` returns a Hash, or, with a schema, an Array of the values of its fields, in order. Any
  other result, such as a String, raises `ArgumentError`, which fails the slice, where v7 raised
  `IOStreams::Errors::TypeMismatch` for a String, and treated a blank one as `nil`. An Array without
  a schema raises too.
* A `nil` that the category keeps, with `nils: true`, is written as an empty row, such as `,` in CSV,
  where v7 wrote a blank line.
* A `Time` is written in ISO 8601, with all of its fraction of a second, and none for a whole second,
  such as `2026-10-13T09:30:00.123456Z` or `2026-10-13T09:30:00Z`. Without a schema, v7 wrote
  `2026-10-13 09:30:00 UTC` to CSV, PSV and fixed width output, and three digits of the fraction to
  JSON, such as `2026-10-13T09:30:00.000Z`. Check that what reads the files accepts it, or return the
  text that it expects, such as `time.utc.strftime("%Y-%m-%d %H:%M:%S UTC")`.
* `Category::Output#render` and `#render_header` are removed. `#header_line` returns the header row.

Output that v7 wrote is still downloaded line for line.

A slice that v7 failed once it had processed some of its records holds the lines that v7 wrote for
them, and v8 cannot add rows in a format to them: its retry fails again, with an `ArgumentError` that
says so. Before you retry such a job, have its failed slices processed again from their first record,
by removing the record that v7 saved for them to resume at, as v8 does once it saved a slice:

~~~ruby
job.input.failed.update_all("$unset" => {processing_record_number: true, processing_at_record: true})
~~~

Their records before the one that failed are then processed again, so make sure that what `perform`
does can be repeated, see
[Transaction and ThrottleDependentJobs apply to the slices of a batch job](#transaction-and-throttledependentjobs-apply-to-the-slices-of-a-batch-job).

### Uploading a range of integers

* Uploading a range, such as `upload(200..421)`, returns, and adds to `record_count`, the number of
  integers in it, 222, where v7 returned the number of ranges, one for each slice of `slice_size`
  integers, 3. Each slice still holds one `[first_id, last_id]` record. So `percent_complete` follows
  the ranges as they are processed, where it stayed 0 until the job completed, and what reads
  `record_count` counts the integers too: `RocketJob::Batch::LowerPriority` lowers the priority of
  such a job by one for each `lower_priority_count` integers, rather than ranges, and the
  `records_per_hour` of its `status` is the integers processed per hour. Change code that reads the
  count that `upload` returns, or `record_count`, as the number of ranges.
* A range that excludes its end, such as `upload(200...421)`, does not upload that end, where v7
  uploaded it, as if the range were `200..421`. Write `200..421` where the end is to be processed.
* A range without an end or a beginning, such as `200..`, raises `ArgumentError`, where v7 raised
  `RangeError`.
* A range with `columns:`, such as `upload(200..421, columns: [:id])`, raises `ArgumentError`, where
  v7 ignored `columns:`, since a range has no columns. Remove `columns:` from such an upload.

### Text is read as UTF-8, and fixed width files as ASCII

IOStreams 3.0 reads the text of each file that is uploaded as UTF-8, and removes a UTF-8 byte order
mark at its start, as v7.3 already read a file without a format, or with a schema:

* A file in a format without a schema, such as CSV, keeps its characters that are not ASCII, such as
  `José`, where v7 removed them. Code that expects only ASCII, such as a system that rejects other
  characters, now receives them. To keep removing them, read the file as ASCII, such as
  `job.upload(IOStreams.path("people.csv").encoding("US-ASCII"))`.
* A character that is not valid in the file's encoding is removed from a tabular format, such as CSV,
  also with a schema, where v7.1 to v7.3 raised `IOStreams::Errors::InvalidEncoding` with one. Set the
  input category's `invalid_characters: :raise` to keep rejecting such a file.
* A spreadsheet (`.xlsx` or `.xlsm`) or a Parquet file is not text, so its rows are read as IOStreams
  gives them, without the category's `encoding`, the removal of non-printable characters, or its
  `invalid_characters`. So a tab in a cell of a spreadsheet uploaded into a category with a format is
  kept, where v7 removed it. Remove it in `perform` where it matters, such as with
  `value.delete("\t")`.

IOStreams 3.0 reads and writes the fixed width format as ASCII, since most fixed width files are
written by programs whose sizes count bytes, such as those on a mainframe:

* A fixed width file with a character that is not ASCII raises `IOStreams::Errors::InvalidEncoding`
  when it is uploaded, and nothing is uploaded. v7 turned each byte of such a character into a space,
  or, with a schema, read the file as UTF-8. Set the file's encoding, such as the input category's
  `encoding: "ISO-8859-1"`, or `"IBM037"` for EBCDIC, or `"UTF-8"` when its sizes count UTF-8
  characters, as a schema did in v7, or set `encoding(replace: " ")` on the path to replace such
  characters with spaces, as a layout did.
* Fixed width output with a value that is not ASCII raises `Encoding::UndefinedConversionError` when
  it is downloaded, where v7 wrote it as UTF-8, so a line with such a character was longer, in bytes,
  than its layout. Set the output category's `encoding`, such as `"ISO-8859-1"`, or the encoding of
  the download path, such as `IOStreams.path("people.txt").encoding(replace: " ")`.
* Output that the `:bz2` and `:encrypted_bz2` serializers write is converted to the output category's
  `encoding`, or to ASCII for fixed width, when each slice is written, so a value that is not ASCII
  fails its slice. Set the output category's `encoding`. An encoding set on the download path of such
  output raises `ArgumentError`, where v7 converted the compressed data.
* A fixed width category reads and writes by its schema, since v8 removes `format_options`. A value
  that is not of the type of its field, such as `N/A` in an `integer` field, fails its record with
  `IOStreams::Errors::InvalidValue`, where a layout read it as `0`, or as the number that its leading
  digits make, and writing a fraction to an `integer` field fails the slice, where a layout truncated
  it. See [Replace format_options with a schema](#replace-format_options-with-a-schema).

### Dirmon entries and Upload File Jobs

Dirmon only skips the files in an entry's archive directory, and in the directories within it: within
a directory named as a relative `archive_directory`, such as `archive`, below the directory that the
entry's pattern starts in, or within an absolute one. v7 skipped every file whose path held the name of
the archive directory anywhere, such as `archived_orders.csv`, the files in `/data/archive_2026`, or
every file that a pattern such as `/srv/archive/incoming/*.csv` matched. So v8 starts a job for each of
those files: move them elsewhere before upgrading if they must not be processed.

Dirmon skips a local file that is a symbolic link, with a warning that names it, where v7 moved and
processed the file that it refers to, which can be outside the directories that the entry watches.
Move or copy each file into a watched directory, rather than linking it there. The files of a
directory that is reached through a symbolic link are still processed.

A Dirmon entry whose pattern is a url with a `.` or `..` directory, also percent-encoded, such as
`sftp://sftp.example.org/in/../secret/*.csv`, is not valid, since a store such as SFTP has no real
paths that resolve them. When
[whitelist paths](dirmon.html#security-restricting-which-paths-may-be-read) are registered, Dirmon
skips each file that such an entry, saved by v7, finds. Write the pattern without them: the listing
below names each entry that is not valid. A local pattern can still have them.

A whitelist path admits only the files within that directory, where v7 admitted every path that
started with the same characters: the whitelisted `/data/in` also admitted the files of `/data/inbox`
and `/data/in_other`. Whitelist each such directory too if Dirmon must still process its files. A
whitelist path that is an SFTP url with a user name, such as `sftp://acme@sftp.example.org/in`, or with
a percent-encoded character, such as `my%20in`, now admits the files within it, where v7 skipped every
one of them, so Dirmon starts processing the files of an entry that watches it. Its user name is not
compared, as IOStreams lists the files without it: on a server that gives each user a root directory
of its own, the whitelisted `sftp://acme@sftp.example.org/in` also admits the files in the `/in` of
another user.

A Dirmon entry, and an `UploadFileJob`, check the category properties that they hold for a batch job
when they are saved: the value of each one, such as an `encoding` that is not valid, or an
`invalid_characters` that is not one of its values, the name of each one, and that the job defines
each category. `input_categories` and `output_categories` must each be a list of the properties of
each category, and a job without categories rejects them. So an entry that v7 saved with a property
that is not valid fails validation, and must be corrected before it can be saved again, such as in
Mission Control. Each error names the category, such as
`Input category main: Unknown property: blah`. An `UploadFileJob` checks its job class and
properties only when it is created, or when they change, so one that v7 saved can still be aborted,
retried or paused, and fails when it runs until they are corrected. Once v8 is deployed, and before
its servers start, list both from a console:

~~~ruby
RocketJob::DirmonEntry.all.each do |entry|
  next if entry.valid?

  puts "#{entry.name}: #{entry.errors.full_messages.join(', ')}"
end

RocketJob::Jobs::UploadFileJob.where(:state.in => %w[queued paused failed]).each do |job|
  errors = RocketJob::Jobs::UploadFileJob.job_errors(job.job_class_name, job.properties)
  puts "#{job.id}: #{errors.join(', ')}" if errors.any?
end
~~~

### A paused Singleton job is active

A job that includes `RocketJob::Plugins::Singleton` is not valid while another job of its class is
running, queued, or now also paused. The check runs whenever such a job is saved, not only when it is
created, so a queued job saved by v7 alongside a paused one of the same class fails the next time it
is saved, such as when a server starts it. Before upgrading, check each such class, and when it has
more than one, abort or destroy all but one of them:

~~~ruby
active = MySingletonJob.where(:state.in => %w[running queued paused]).to_a
if active.size > 1
  active.each do |job|
    puts "#{job.id} #{job.state}"
  end
end
~~~

### A slice whose callbacks halt fails

A `before_slice` callback that halts the slice callbacks with `throw(:abort)`, or an `around_slice`
callback that does not yield, now fails the slice with `RocketJob::Batch::Worker::SliceHalted`, so
the job fails once only failed slices are left, and its retry processes the records of the slice. v7
removed such a slice as though its records had been processed, so they were lost without a word, and
the job could complete without them. A job that halted to skip a slice on purpose must skip its
records in `perform` instead, see [Batch callbacks](batch.html#batch-callbacks).

### Transaction and ThrottleDependentJobs apply to the slices of a batch job

`RocketJob::Plugins::Transaction` wraps each slice of a batch job in a transaction, and
`RocketJob::Plugins::ThrottleDependentJobs` throttles its slices, whether the job includes them
before or after `RocketJob::Batch`. v7 did so only when the job included them after it: a job that
included `Transaction` first had a transaction around each record, and one that included
`ThrottleDependentJobs` first did not throttle its slices. So check each batch job that includes
one of them before `RocketJob::Batch`:

* With `Transaction`, a record that raises now also rolls back the changes that the records of its
  slice before it made, and the transaction stays open while the whole slice is processed, so lower
  the `slice_size` where a transaction must stay short.
* With `ThrottleDependentJobs`, the job's slices are not processed while one of its
  `dependent_jobs` is running, where v7 only kept the job from starting.

In every batch job with `Transaction`, a slice whose transaction rolled back, because a record raised,
or a slice callback that runs within the transaction, is now processed again from its first record
when it is retried, see [Transactions](guide.html#transactions). v7 resumed at the record that failed,
so the changes that the records before it made, which the transaction rolled back, were lost. The
results of that attempt replace the output that the failed attempt stored, and with
`RocketJob::Batch::Statistics`, the counts of the attempt that rolled back are not kept. What
`perform` does outside the transaction, such as calling another service, is done again for the
records before the one that failed, so make it safe to repeat.

What the slice callbacks within the transaction changed is now rolled back too when one of them halts
the slice callbacks, such as with `throw(:abort)`, or stops the job, such as with `pause!`, since
they run again when the slice is processed. v7 committed it.

A slice that v7 failed still resumes at the record that failed when it is retried on v8, since v7 did
not save whether its transaction rolled back. When v7 put the transaction around each slice, because
the job included `Transaction` after `RocketJob::Batch`, the changes of the records before the one
that failed were rolled back: before you retry such a job, have its failed slices processed again
from their first record, by removing the record that v7 saved for them to resume at. Remove it under
both of its names, since v8 moves it to `processing_at_record` once it saves the slice, such as when
a failed record is corrected in Mission Control:

~~~ruby
job.input.failed.update_all("$unset" => {processing_record_number: true, processing_at_record: true})
~~~

When v7 put the transaction around each record instead, because the job included `Transaction`
before `RocketJob::Batch`, the records before the one that failed were committed, so retry the job as
it is, unless its output category has a format: such a slice must be processed again from its first
record, which does those records again, see
[Output in a format is written by IOStreams](#output-in-a-format-is-written-by-iostreams).

### A job paused while queued resumes to queued

A job that ran before, such as one that failed and was retried, and that is then paused while queued,
now resumes to `queued`, since pausing a queued job clears its `started_at`. v7 kept it, so such a job
resumed to `running`, where no worker runs it, and stayed there. A job that v7 paused this way still
holds its `started_at`, and would resume to `running` on v8 too. Before resuming paused jobs on v8,
clear it on each paused simple job whose class cannot be paused while it runs:

~~~ruby
RocketJob::Job.where(state: "paused", :started_at.ne => nil).each do |job|
  next if job.is_a?(RocketJob::Batch) || job.class.pausable

  job.unset(:started_at)
end
~~~

A batch job holds a `started_at` only when it was paused while it ran, so it needs nothing. A simple job
whose class sets `self.pausable = true` can be paused while it runs too, and then keeps its
`started_at` to resume to `running`: check by hand those of its paused jobs that v7 paused while queued.

### perform_now does not save a Cron or ProcessingWindow job that is not saved

`perform_now` runs a job that includes `RocketJob::Plugins::Cron` or
`RocketJob::Plugins::ProcessingWindow`, and that is not saved, such as one built with `new`, in
memory, without saving it, as it runs any other job. v7 saved such a job: a Cron job then scheduled
its next run, and a ProcessingWindow job outside its processing window was saved and queued rather
than run. So such a Cron job run with `perform_now`, such as from a console or a test, no longer
schedules its next run, and such a ProcessingWindow job runs at once, also outside its window. Use
`create!` where the next run is to be scheduled, or the job is to wait for its window, see
[Running a job in a console](guide.html#running-a-job-in-a-console). A saved job, such as one read
with `queued.first`, still schedules its next run, or is queued outside its window, as in v7.

### Declare what perform receives with an input contract

A batch job can now declare the fields that `perform` needs, and their types, with `input_contract`,
so that `perform` receives a record of the contract, whatever the format of the file, see
[Declaring what perform receives](batch.html#declaring-what-perform-receives). A job without a contract
works as before, so adopting one is optional, and can be done one job at a time.

To move a job that reads a `Hash` of a file's columns onto a contract:

1. Declare a field for each value that `perform` reads, with its type, and `fields_match "partial"`
   or `"subset"` when the files have other columns too. IOStreams drafts one from a sample file, such
   as `puts IOStreams.path("sample.csv").infer_schema(sample: 1_000).to_dsl("OrderContract")`, see
   [Drafting a contract](https://iostreams.reidmorrison.com/contracts.html#drafting-a-contract).
2. Read each value by its field, such as `order.amount` in place of `row["amount"]`, and remove the
   conversions that the contract now makes, such as `row["amount"].to_d`, and checks for a blank row
   of a file, which a contract skips. A record of `upload_slice` is kept even when its values are all
   `nil`.
3. Keep the `format`, `encoding` and `schema` of the input category, which still describe the file. A
   category without a declared format reads the format of each file from its name (`:auto`).

A job that uploads a range declares `input_contract RocketJob::Batch::RangeContract`, and reads
`range.first_id` and `range.last_id`, or `range.to_range`, in place of the Array of its two ids. A
record of a contract is not an Array, so `first_id, last_id = range` sets `first_id` to the record and
`last_id` to `nil`, without raising. `RocketJob::Jobs::ReEncrypt::RelationalJob` now declares it, so a
subclass that overrides its `perform` reads the ids of each range the same way.

Deploy the contract once the queued and running jobs of that class have finished. A job uploaded
before the deploy is read through the contract after it: one uploaded without a format holds the text
of each line, which a contract cannot read, so its slices fail, also when they are retried, and a file
without a field that the contract requires fails its slices with `IOStreams::Errors::InvalidHeader`.

### A server reloads code in development

`bundle exec rocketjob` reloads the application's code where Rails reloads it, such as in
development, see [Changing a job's code](guide.html#changing-a-jobs-code). There, each worker
reads a job and works on it in the Rails executor, as the jobs of Sidekiq and Active Job run, so the
Active Record query cache is on while it does, for a batch job across the slices that it works on
until it next checks for other jobs, and `ActiveSupport::CurrentAttributes` are cleared after it.
Where Rails does not reload code, such as in production, workers run jobs as before.

A server also loads the application as Rails does in production when it starts, also where
`config.eager_load` is false, such as in development: it runs the `before_eager_load` hooks, such as
those of `config.before_eager_load`, loads every class in the eager load paths, such as `app/jobs`,
and has each framework and engine in `config.eager_load_namespaces` load itself, once the application
has initialized, so the hooks run after its `after_initialize` blocks, rather than before them. After
each reload it loads the application's classes again. Before, a worker could read a job whose class another worker
was still loading, and run it without its `perform`, which raised `NotImplementedError`. A file that
fails to load, in the application, its engines, or a gem with a Zeitwerk loader of its own, now stops
the server from starting, in development too, as does a `before_eager_load` hook that raises.

### A server without Rails requires the gems of the default group

`rocketjob` without Rails requires the gems of the `Gemfile` that are in no group, as well as those of
the group of its environment, such as `production`, as a Rails application does, where v7.3 required
only the latter. So a gem in no group that cannot be loaded as the server starts, such as one that
needs a library that the server does not have, now stops it from starting: mark such a gem
`require: false` in the `Gemfile`, and require it in the code that uses it, see
[Standalone Installation](installation.html#standalone-installation).

### Semantic Logger v6 is required

Rocket Job v8 requires Semantic Logger v6, a pre-release until 6.0.0 is released. Rocket Job v7.3
runs on Semantic Logger v5 or v6, so upgrade Semantic Logger, and in a Rails application Rails
Semantic Logger, to v6 on their own first, while still on v7.3, and deploy that before upgrading to
v8, see [Upgrade Semantic Logger to v6](#upgrade-semantic-logger-to-v6). Then a problem with the new
Semantic Logger shows up on its own, before v8 also renames Rocket Job's metrics, see
[Metrics follow the OpenTelemetry names](#metrics-follow-the-opentelemetry-names).

Then upgrade Rocket Job. In a Rails application, keep `rails_semantic_logger` at v6: without a
version, Bundler can choose `rails_semantic_logger` 5.3, which is not supported with Semantic Logger
v6.

~~~ruby
# Gemfile
gem "rails_semantic_logger", "~> 6.0.0.beta1"
gem "rocketjob"
~~~

v8 requires Semantic Logger v6 itself, so the Gemfile no longer needs to name `semantic_logger`, in
a Rails application or not.

Once a metric appender is added, Semantic Logger v6 records metrics whatever the log level, also
under v7.3, so each metric that Rocket Job records, such as the duration of each job, is recorded also
on a server started with `--log_level warn`, where Semantic Logger v5 recorded it only when its log
entry was logged. See
[Upgrading to Semantic Logger v6](https://logger.reidmorrison.com/upgrading.html#upgrading-to-semantic-logger-v6)
for its other changes.

### Symmetric Encryption v5 is required

Rocket Job v8 requires Symmetric Encryption v5, while v7.3 requires v4.6, so Symmetric Encryption is
upgraded with Rocket Job. The data that an existing `config/symmetric-encryption.yml` encrypted, in
the slices of an encrypted category or in an encrypted field, stays readable: each cipher names its
own `cipher_name`, and one that leaves it out is still `aes-256-cbc`.

Symmetric Encryption v5 refuses some configurations when it loads them that v4.6 accepted, so a
server that started under v7.3 can fail to start under v8:

* A key or iv that is not the length its cipher requires.
* An AWS or Google Cloud KMS key file that other users can read, or that another user owns.
* Ciphers whose encodings cannot read each other.

Start the application under v8 in each environment, with that environment's keys, before deploying
there.

Data that cannot be decrypted raises `SymmetricEncryption::DecryptionError`, where v4.6 raised
`OpenSSL::Cipher::CipherError`, so a `#perform` that rescues `OpenSSL::Cipher::CipherError`, such as
to skip a value that it cannot decrypt, no longer rescues it: rescue
`SymmetricEncryption::DecryptionError` instead. `SymmetricEncryption::CipherError` is now the
deprecated name of `SymmetricEncryption::Error`, so a `rescue SymmetricEncryption::CipherError` also
rescues a key that is missing or not configured, and would skip every value rather than fail the
job: rescue `SymmetricEncryption::DecryptionError` there too. See
[Exceptions have classes of their own](https://encryption.reidmorrison.com/upgrading.html#exceptions-have-classes-of-their-own).

IOStreams 3.0 reports a damaged `.enc` file that a job uploads or reads as
`IOStreams::Errors::MissingKey` under Symmetric Encryption v5, rather than as
`IOStreams::Errors::Corrupt`, as though its key were missing. To have each failure reported as what
it is, register Symmetric Encryption's own format for `.enc` files, once both gems are loaded, such
as in an initializer:

~~~ruby
IOStreams.register_extension(:enc, SymmetricEncryption::IOStreams::Format)
~~~

See [Upgrading to v5](https://encryption.reidmorrison.com/upgrading.html#upgrading-to-v5) for the
other changes, such as the removal of `attr_encrypted`.

`symmetric-encryption --generate` now writes the authenticated cipher `aes-256-gcm`, which detects
an encrypted value that was changed, rather than decrypting it to whatever the changed bytes
decrypt to. To move an existing application to it, add an `aes-256-gcm` key as described in
[Upgrading to v5](https://encryption.reidmorrison.com/upgrading.html#new-configurations-are-generated-with-aes-256-gcm),
and keep the old key as a secondary cipher, so that the slices and fields that it encrypted stay
readable. Before the new key becomes the active key:

* Check each column that holds encrypted values: an `aes-256-gcm` value can be longer, by up to 52
  base64 characters for a value without a header, as that guide says.
* Encrypt again the values without a header, written under `always_add_header: false`, as
  [Key Rotation](https://encryption.reidmorrison.com/key_rotation.html) describes.
* Stay on v8: Rocket Job v7.3 runs on Symmetric Encryption v4.6, which cannot read what
  `aes-256-gcm` encrypts, so v7.3 servers cannot be brought back once the new key encrypts.

Once the new key is the active key, the [Re-Encrypt Job](jobs.html#re-encrypt-job) encrypts the
`encrypted_` columns of a relational database again with it.

### MongoDB commands are logged as the driver logs them

v7 replaced the two lines that the MongoDB driver logs for each command, one as it starts and one as
it completes, with one `Mongo` entry at the `debug` level, holding its duration and the whole
command. v8 leaves the driver's logging as it is:

* In a Rails application, Rails Semantic Logger v6 logs one structured entry for each command as it
  completes, at the `debug` level, with its duration, whose message is the command, such as `find`,
  or `find failed`. v7 kept it from logging them.
* Elsewhere, the driver logs its own two lines through `Mongo::Logger.logger`, at the `debug` level,
  as plain text. The `rocketjob` command sets that logger to `SemanticLogger[Mongo]` and keeps it at
  the server's log level, so a server started with `--log_level debug` still logs the commands, now
  among the driver's other `debug` lines, such as those on its connections to the servers.
* In any other process outside Rails, such as a script that queues jobs, `Mongo::Logger.logger` is
  the driver's own logger, to standard output, unless the application sets one. As Mongoid loads its
  configuration, it gives the logger in place then the level of its `log_level`, `:info` by default,
  so set `log_level: :debug` in the `options` of `mongoid.yml` to log the commands there. A Semantic
  Logger logger set afterwards, such as `Mongo::Logger.logger = SemanticLogger[Mongo]` after
  `RocketJob::Config.load!`, has no level of its own: it follows `SemanticLogger.default_level`.
* The driver cuts the text of each command to its first 250 characters. To log a client's commands
  whole, set `truncate_logs: false` in its `options` in `mongoid.yml`, such as for `rocketjob`, which
  holds the jobs. For `rocketjob_slices` it would also log the records of every slice in full:

~~~yaml
development:
  options:
    log_level: :debug
  clients:
    rocketjob:
      options:
        truncate_logs: false
~~~

### Metrics follow the OpenTelemetry names

Rocket Job's metrics are renamed to follow the
[OpenTelemetry semantic conventions](https://opentelemetry.io/docs/specs/semconv/general/naming/), with
the class of the job as the dimension `rocket_job.job.class` rather than in the name, and are
recorded through one logger, `RocketJob`, rather than the logger of each job class:

| v7 | v8 |
| --- | --- |
| `MyJob/perform` | `messaging.process.duration` |
| `MyJob/slice` | `rocket_job.slice.duration` |
| `MyJob/before_batch`, `MyJob/after_batch` | `rocket_job.batch.callback.duration`, by `rocket_job.batch.callback.name` |
| `MyJob/dependent_jobs_throttle` | `rocket_job.throttles`, by `rocket_job.throttle.name`, for every throttle |

An Active Job that Rocket Job runs, which v7 recorded as `RocketJob::Jobs::ActiveJob/perform`, is
recorded under the class of the Active Job, such as `WelcomeEmailJob`, as `rocket_job.job.class`.

Update the dashboards and alerts that read them. v8 records more, see [Metrics](guide.html#metrics).

### The job's id is tagged as job_id

Each log entry written while a job runs is tagged with the job's id as `job_id`, where v7 tagged it as
`job`. Change any search, alert or dashboard that finds the entries of a job by the `job` tag to use
`job_id`. It is the name that Rails Semantic Logger's Logs dashboard filters by, beside the `jid` of
Sidekiq and the `provider_job_id` of Active Job, so its "Job id" filter now finds the entries of a
Rocket Job job too. Each entry is also tagged with the job's class as `job_class`, which its "Job"
filter finds, as Active Job tags its own.

A job that Active Job runs on Rocket Job is tagged with the class of the Active Job as `job_class`, and
the id that Active Job gave it as `job_id`, as Active Job tags the entries that the job logs itself,
and with the id of its Rocket Job job as `provider_job_id`. The entry with which Dirmon logs each
Upload File Job that it creates names the id of the job that it will upload the file into as
`downstream_job_id`, where v7 named it `job_id`.

### Removed

These were deprecated or unused, and are removed in v8:

* `RocketJob::Plugins::Restart`, deprecated in v6. Use `RocketJob::Plugins::Cron`, see
  [Scheduled jobs](guide.html#scheduled-jobs).
* `RocketJob::LookupCollection`, which was not used by Rocket Job, and whose `upload` always raised
  `ArgumentError`.
* `#work_first_slice` of a batch job, deprecated in v6. In a `before_batch` callback, read the records
  of the first slice with `input.first` instead.
* The translation of batch jobs saved by v5 into v6 categories, when they are read. A job saved by
  v5, and never saved since by v6 or v7, cannot be read by v8: finish or destroy such jobs, or open
  and save them with v7, before upgrading.
* `upload_arel`, `upload_mongo_query`, `upload_integer_range` and
  `upload_integer_range_in_reverse_order` of a batch job, deprecated in v6. Call `upload` with the
  query or the range instead, with the columns to upload as `columns:`, see
  [Uploading input data](batch.html#uploading-input-data):

  ~~~ruby
  # Before
  job.upload_arel(User.where(country_code: "US"), :user_name, :zip_code)
  job.upload_mongo_query(User.where(state: "FL"), :zip_code)
  job.upload_integer_range(1, 1_000_000)
  job.upload_integer_range_in_reverse_order(1, 1_000_000)

  # After
  job.upload(User.where(country_code: "US"), columns: %i[user_name zip_code])
  job.upload(User.where(state: "FL"), columns: [:zip_code])
  job.upload(1..1_000_000)
  job.upload(1_000_000..1)
  ~~~

  `upload` does not take a block with a query. Where a block passed to `upload_arel` or
  `upload_mongo_query` returned the record to upload for each model or document, write the records
  in a block of `upload` instead:

  ~~~ruby
  # Before
  job.upload_arel(User.where(country_code: "US")) do |user|
    user.email.downcase
  end

  # After
  job.upload do |records|
    User.where(country_code: "US").find_each do |user|
      records << user.email.downcase
    end
  end
  ~~~

  A range
  is uploaded in the direction it is written, so where `upload_integer_range(first, last)` was called
  with bounds that it computed, which uploaded nothing when `last` was less than `first`, check for
  that before calling `upload(first..last)`, which uploads the range in reverse instead. A range that
  excludes its end, such as `1...100`, does not upload it. The
  `before_code` of an `OnDemandBatchJob` that calls one of them, as its documentation showed, raises
  `NoMethodError` when the job runs: change it to call `upload`, including in the jobs that are already
  saved, such as a scheduled one, which copies its `before_code` to its next run.
* `upload_file_name` and `upload_file_name=` of a batch job, deprecated in v6, which read and set the
  `file_name` of its input category. Use the input category instead, such as
  `job.input_category.file_name = "orders.csv"`. The `upload_file_name` of an `UploadFileJob`, and a
  field of that name on a simple job, are not affected. Mission Control showed and logged it, so
  upgrade Mission Control to a release that supports v8.
* The `on_first:` option of `upload`, deprecated in v7.2, which raises `ArgumentError`. Every record
  of a file without a header row, such as JSON or fixed width, is uploaded, including the first,
  which `on_first` left out. See [Replace on_first](#replace-on_first).
* The `delimiter:`, `buffer_size:` and `embedded_within:` options of `upload`, deprecated in v7.2,
  which raise `ArgumentError`, as does any other option that `upload` does not take. See
  [Line options of upload](#line-options-of-upload).
* The `format:`, `format_options:` and `default_format:` options of `upload`, which v7 applied only
  with `stream_mode:`, and which raise `ArgumentError`, as `schema:` does, since IOStreams 3.0 reads
  them only from the path. Set the format and the schema on the input category instead, see
  [Replace the :hash mode with validate_rows](#replace-the-hash-mode-with-validate_rows). With
  `format: :auto`, the category reads the format that the path gives, so set it on the path for a file
  whose name does not give it, such as `job.upload(IOStreams.path("orders.txt").format(:psv))`, in
  place of `default_format:`. A schema set on the path raises `ArgumentError` too, unless it is the
  category's.

## Upgrading to v7.3

v7.3 adds two rake tasks: one lists what to change in the database before upgrading to v8, and the
other makes the changes that need no change of code. It also runs on Semantic Logger v6, which v8
requires, as well as v5, see [Upgrade Semantic Logger to v6](#upgrade-semantic-logger-to-v6).
Upgrade to v7.2 first, see
[Upgrading to v7.2](#upgrading-to-v72), and change the code that its deprecation warnings name. v7.3
deprecates nothing more, and needs no other change.

### Check the database before upgrading to v8

The deprecation warnings name the code to change, but not what the database holds, which v8 cannot
use, or uses differently, since reading a saved document back reports no warning. In a Rails
application, list it with:

~~~bash
bin/rails rocket_job:upgrade:check
~~~

It loads the job classes, those of the application, its engines and the gems that load their
classes with Zeitwerk, changes nothing, and lists:

* each category option that v8 removes, in a job class, a saved job that can still run, a Dirmon
  entry or an `UploadFileJob`, with the schema that replaces it, see
  [Propose the schema of each category](#propose-the-schema-of-each-category),
* each Dirmon entry and `UploadFileJob` whose properties name a category that its job class does not
  define, which v8 does not save, see
  [A category that only a subclass defines](#a-category-that-only-a-subclass-defines),
* each batch job whose categories Rocket Job 5 saved, which v8 cannot read: destroy it, or save it
  with v7, which saves its categories as v8 reads them,
* each paused job that was paused while queued, after an earlier run, such as a job that failed and
  was retried, and still holds the `started_at` of that run, so that it resumes to `running`, where no
  worker runs it: unset its `started_at`. A job whose class sets `self.pausable = true` can be paused
  while it runs, so it is not listed: check those of its paused jobs that failed before yourself, and
* each class of jobs that includes `RocketJob::Plugins::Singleton` with a job that is running, queued
  or paused while another job of the class, or of one of its subclasses, is too. v8 counts a paused
  job as active, so the job of the class fails validation when it is saved, such as when a server
  starts it: abort or destroy all but one of them.

Outside Rails, run the same from a console of the application, once its job classes are loaded. In
a Rails console, load them first with `Rails.application.eager_load!` and
`Zeitwerk::Loader.eager_load_all`:

~~~ruby
puts RocketJob::Upgrade.report
~~~

Run it again once the servers are stopped for the upgrade to v8, with v7.3 still deployed, since the
jobs that run until then can add to what it lists, such as a scheduled job whose next run is created
from it.

### Change the database before upgrading to v8

`rocket_job:upgrade:apply` makes the changes from the check that need no change of code:

* the schema proposal of each Dirmon entry, `UploadFileJob` and queued job, which it sets in the
  entry's or the job's properties, or in the job's category. It sets each removed option to its
  default, rather than remove it, so that the option does not take the value that the job class
  defines instead,
* each batch job whose categories Rocket Job 5 saved, which it saves with v7, and
* each paused job that would resume to `running`, whose `started_at` it unsets.

What it cannot change stays for the check to list: the code of a job class, a proposal with notes
that say it cannot be translated, such as for a job that should finish first, and the Singleton jobs
to abort or destroy.

It loads the job classes, as the check does, and first only shows each change, what the document
holds before and after, and what to check:

~~~bash
bin/rails rocket_job:upgrade:apply
~~~

~~~
Dirmon entry "Imports" 6759c1a2e4b0f81d2c3a4b5c, input category main, in its properties
  Before: {"input_categories" => [{"name" => "main", "format" => "csv", "allowed_columns" => ["first_name", "zip_code"]}]}
  After:  {"input_categories" => [{"name" => "main", "format" => "csv", "allowed_columns" => nil, "schema" => {...}}]}
  Check: A name that 7.0 cleansed from a column with letters that are not ASCII lost them, ...

Would change 1 of 1. Review each change, then run again with confirm: true, or CONFIRM=true with the rake task, to make them.
2 more to change by hand, such as in the code of a job class: see rocket_job:upgrade:check, or RocketJob::Upgrade.report.
~~~

Before making them, read what each says to check, and read a recent file of each Dirmon entry with
its proposal, see `#dry_run` in
[Propose the schema of each category](#propose-the-schema-of-each-category). Then make every change,
or only those of the Dirmon entries and jobs whose ids `ONLY` names, separated by commas, such as to
leave out a proposal to change by hand:

~~~bash
bin/rails rocket_job:upgrade:apply CONFIRM=true
bin/rails rocket_job:upgrade:apply CONFIRM=true ONLY=6759c1a2e4b0f81d2c3a4b5c,6759c1a2e4b0f81d2c3a4b5d
~~~

Keep what it prints: to undo a change, set each value that it changed back to the one shown in
`Before`. It shows a path or url without its user name and password, as Mission Control does, so
leave a path or url as it is stored, rather than copy it from `Before`. A change that fails is shown,
and the others are made. A queued job, `UploadFileJob` or paused job is changed only
while it is still in the state that it was read in, so one that a server started since is shown as
not changed: run the check again.

Outside Rails, run the same from a console of the application, once its job classes are loaded:

~~~ruby
puts RocketJob::Upgrade.apply
puts RocketJob::Upgrade.apply(confirm: true)
puts RocketJob::Upgrade.apply(confirm: true, only: ["6759c1a2e4b0f81d2c3a4b5c"])
~~~

Or apply one proposal, which returns what the document held before and after:

~~~ruby
entry    = RocketJob::DirmonEntry.find_by(name: "Imports")
proposal = entry.schema_proposals.first

# Show the change without making it
proposal.apply(save: false)

# Make the change, and save it
proposal.apply
~~~

As with the check, run it again once the servers are stopped for the upgrade to v8, with v7.3 still
deployed.

### Upgrade Semantic Logger to v6

v8 requires Semantic Logger v6. v7.3 runs on Semantic Logger v5 or v6, so upgrade Semantic Logger,
and in a Rails application Rails Semantic Logger, to v6 on their own, while still on v7.3. Deploy,
and only then upgrade to v8. Semantic Logger v6 is a pre-release until 6.0.0 is released, which
Bundler only chooses when the Gemfile asks for it:

~~~ruby
# Gemfile
gem "semantic_logger", "~> 6.0.0.beta1"
# Only in a Rails application:
gem "rails_semantic_logger", "~> 6.0.0.beta1"
gem "rocketjob", "~> 7.3"
~~~

Upgrade `rails_semantic_logger` at the same time: without a version, Bundler can choose
`rails_semantic_logger` 5.3, which is not supported with Semantic Logger v6. See
[Upgrading to Semantic Logger v6](https://logger.reidmorrison.com/upgrading.html#upgrading-to-semantic-logger-v6),
and in a Rails application
[Upgrading Rails Semantic Logger to v6](https://logger.reidmorrison.com/rails-upgrading.html#upgrading-to-v6),
for their other changes.

To stay on Semantic Logger v5 for now, name it in the Gemfile, such as with
`gem "semantic_logger", "~> 5.4"`: since v7.3 runs on either, once Semantic Logger 6.0.0 is released
`bundle update` can otherwise move an application to v6. In a Rails application,
`gem "rails_semantic_logger", "~> 5.4"` keeps it on v5 too.

v7.3 logs each MongoDB command itself, as a `Mongo` entry at the `debug` level with the whole
command, also on Rails Semantic Logger v6. So the entries that Rails Semantic Logger v6 logs for
MongoDB commands instead, one for each command, whose message is the command, such as `find`, do
not appear on v7.3.

Rocket Job records the same metrics on Semantic Logger v6, with the same names, each starting with
the name of the job's class, such as `MyJob`:

* `MyJob/perform`, the duration of each run of a job that is not a batch job,
* `MyJob/slice`, the duration of each slice of a batch job,
* `MyJob/before_batch` and `MyJob/after_batch`, the duration of its `before_batch` and
  `after_batch` callbacks, and
* `MyJob/dependent_jobs_throttle`, a count of each time that `ThrottleDependentJobs` holds a job
  back.

Without a metric appender, each is only part of its log entry, as on v5. Once one is added, such as
with `SemanticLogger.add_appender(metric: :statsd)`, Semantic Logger v6:

* records each metric whatever the log level, such as on a server started with `--log_level warn`,
  where v5 recorded it only when its log entry, such as `Completed #perform`, was logged. The log
  entries still follow the log level,
* adds the dimension `error.type`, the class name of the exception, to the metric of a run, a slice
  or a callback that raises, so that failures are a series of their own, and
* sends each metric once per interval, 60 seconds by default, rather than once for each run or
  slice: a duration as a histogram, and a count as a counter.

So expect higher counts on a server that logs above `:info`. On Splunk Observability Cloud
(SignalFx), a metric with the dimension `error.type` is sent under its own name, such as
`MyJob.perform`, rather than as `Application.average` with the dimensions `class` and `action`, as
the metric of a run that does not raise still is.

## Upgrading to v7.2

v7.2 prepares an application for v8. Upgrade to v7.1 first, see
[Upgrading to v7.1](#upgrading-to-v71). v7.2 reports a deprecation warning for each of the other
options that v8 removes, and for each upload of a query that v8 uploads differently, see
[Uploading a query](#uploading-a-query), and adds what replaces them. The deprecated options keep
working. Its warnings are reported as v7.1 reports its own, see
[Find the deprecated options that you use](#find-the-deprecated-options-that-you-use), and
`RocketJob::SchemaProposal` lists the saved documents that still hold an option that v8 removes, see
[Propose the schema of each category](#propose-the-schema-of-each-category).

### Replace the :array upload mode

An input category's `mode: :array`, and the `stream_mode: :array` of `upload`, are deprecated, and
removed in v8. A category with a schema cannot use them. Use the default `:line` mode, in which each
worker parses its lines, and leave out `stream_mode:`:

~~~ruby
# Before (deprecated)
input_category format: :csv, mode: :array

# After
input_category format: :csv
~~~

A category without a format does not parse its lines, so `stream_mode: :array` was what read each
line of a file into an Array. Give such a category the format of its files, or `format: :auto` to
take it from the file name, so that the workers read each line, and `#perform` receives a Hash keyed
by the columns of the header row, rather than an Array. `stream_mode: :array` uploaded the first
line of a file as a record too, so for a file without a header row, also give the category a schema
with `"header" => false` and a field for each column, in order, see
[Replace the column options with a schema](#replace-the-column-options-with-a-schema): otherwise its
first line is read as the header row.

To also parse every line when the file is uploaded, so that a file with a problem is found before it
is processed, use `validate_rows: true`, see
[Replace the :hash mode and stream_mode](#replace-the-hash-mode-and-stream_mode).

### Replace the :hash mode and stream_mode

An input category's `mode: :hash`, and the `stream_mode:` of `upload`, are deprecated, and removed in
v8. An input category's `validate_rows: true`, and the `validate_rows:` of `upload`, replace them: each
line of a file in the category's format is parsed while the file is uploaded, so that a file with a
line that cannot be read, or with a value that is not valid for its field in the schema, uploads
nothing. The lines are still uploaded as they are, and the workers parse them:

~~~ruby
# Before (deprecated)
input_category format: :csv, mode: :hash, schema: "schemas/people.json"
job.upload("people.csv", stream_mode: :hash)

# After
input_category format: :csv, validate_rows: true, schema: "schemas/people.json"
job.upload("people.csv", validate_rows: true)
~~~

* `validate_rows` also validates the lines of a category without a schema, which `mode: :hash` did
  not.
* A category without a format, which `stream_mode: :hash` read a file into Hashes for, gives the
  category `format: :auto` instead, so that the workers read each line into a Hash, in the format of
  the file name. Leave out `stream_mode: :line`, which is the default.
* `upload` with a block does not validate the records that it writes in 7.2, and raises for
  `validate_rows: true`. v8 also validates the lines that the block writes.
* Until it is removed, `stream_mode:` decides alone whether a file is validated, over the category's
  `validate_rows`. So in a category with `validate_rows: true`, replace `stream_mode: :line` by
  `validate_rows: false`, rather than leave it out.
* v8 raises `ArgumentError` whenever `stream_mode:` is passed, also as `nil`, whatever is uploaded,
  so v7.2 warns for it then too: remove it from every call. `stream_mode: nil` uploads a file as if
  it were left out.
* In a category with a format, 7.2 uploads the lines of a file in `stream_mode: :hash`, reading its
  header row, and parses each one first, as `validate_rows: true` does. 7.1 raised
  `IOStreams::Errors::TypeMismatch` for a file with a header row, such as CSV, without a schema. For
  a file without a header row, such as JSON, in a category without a schema, the options of `upload`
  that describe the columns of a file, such as `allowed_columns:`, are still accepted, and have no
  effect there, as in 7.1.
* 7.2 raises `ArgumentError` for a `stream_mode:` other than `:line`, `:array` or `:hash`, such as
  `:hashes`, as 7.1 did without a schema. With a schema 7.1 read one as `:hash`.
* v8 reads a job saved with `mode: :hash` in a category with a format as `validate_rows: true`, unless
  its `validate_rows` is false. With a schema that is what `mode: :hash` did, so such a job need not
  change. Without a schema `mode: :hash` did not validate the lines, so remove it, rather than replace
  it, to keep uploading a file with a line that cannot be read. The
  [schema proposals](#propose-the-schema-of-each-category) make both changes, in job classes and in
  saved jobs, Dirmon entries and `UploadFileJob`s.

Servers running v7.0 or v7.1 cannot read `validate_rows`, so upgrade every server before giving any
Dirmon entry or `UploadFileJob` one.

### Replace on_first

The `on_first:` option of `upload` is deprecated, and removed in v8. Its lambda was called with the
header row of a file, or, for a file without one, such as JSON or fixed width, with the first
record, which was then not uploaded. v8 raises `ArgumentError` whenever `on_first:` is passed, also
as `nil`, whatever is uploaded, so v7.2 warns for it then too: remove it from every call.

Rocket Job reads the header row of a file in a format that has one, such as CSV, itself, so a
lambda that only reads it can be removed. 7.2 also sets its columns in `job.input_category.columns`,
but do not read them there in place of the lambda: v8 leaves them nil, since each slice holds the
header row of its file. To check the columns of a file, describe them with the category's schema,
which raises `IOStreams::Errors::InvalidHeader` during the upload when the header row does not match
its fields:

~~~ruby
# Before (deprecated)
job.upload(file_name, on_first: ->(header) { raise "No zip column" unless header.include?("zip") })

# After
input_category format: :csv,
               schema: {
                 "fieldsMatch"  => "subset",
                 "extraColumns" => "keep",
                 "fields"       => [{"name" => "zip"}]
               }
~~~

`"fieldsMatch" => "subset"` requires the `zip` column, in any position, and accepts the other
columns of the file, which `"extraColumns" => "keep"` keeps in each record. Without `fieldsMatch` a
schema requires exactly the columns of its fields, in their order. Add `"keyType" => "cleansed"` to
keep the keys of the other columns cleansed, as without a schema, such as `first_name` for the column
`First Name`: without it they are keyed as they are in the file, so `record["first_name"]` is nil,
without an error.

To leave out the first record of a file without a header row, such as the control record at the
start of a fixed width file, upload the file with a block that writes every line but that one:

~~~ruby
# Before (deprecated)
job.upload(file_name, on_first: ->(line) { job.control_record = line })

# After
job.upload(file_name: file_name) do |lines|
  first = true
  IOStreams.path(file_name).encoding("UTF-8").each(:line) do |line|
    if first
      job.control_record = line
      first              = false
    else
      lines << line
    end
  end
end
~~~

The block reads the file itself, as UTF-8 here: without an encoding IOStreams 2.2 reads its lines as
binary, and one with a letter that is not ASCII, such as `José`, cannot be uploaded. For a file in
another encoding, give the path that one instead, such as
`IOStreams.path(file_name).encoding("ISO-8859-1")`.

### Line options of upload

The `delimiter:`, `buffer_size:` and `embedded_within:` options of `upload` are deprecated, and
removed in v8, which reads the lines of a file itself:

* `delimiter:` IOStreams detects the line endings of a file, `\r\n` or `\n`, so remove it. A file
  whose records are separated by something other than a line ending cannot be uploaded as a file in
  v8: write its records in the block of `upload` instead, reading the file with the `delimiter:` of
  IOStreams, which streams it rather than reading the whole file into memory.
* `buffer_size:` only tuned how much IOStreams read at a time, so remove it.
* `embedded_within:` kept a quoted value that holds line breaks in its line. In v8 the format of the
  input category, such as CSV, reads such a value, so remove it and give the category its format.

~~~ruby
# Before (deprecated)
job.upload(file_name, delimiter: "|")

# After
job.upload do |records|
  IOStreams.path(file_name).encoding("UTF-8").each(:line, delimiter: "|") do |record|
    records << record
  end
end
~~~

The block reads the file as UTF-8, since without an encoding IOStreams 2.2 reads its records as
binary, see [Replace on_first](#replace-on_first): give the path the encoding of the file.

v7.2 reads a quoted value that holds line breaks in the format of the path that is uploaded, not in
that of the input category. A file whose name gives its format, such as `people.csv`, has one. An
IO, or a file whose name does not give its format, such as `people.txt`, has none, so without
`embedded_within:` v7.2 splits such a value into two records. Give the path its format before
removing `embedded_within:`:

~~~ruby
# Before (deprecated)
job.upload(io, embedded_within: '"')
job.upload("people.txt", embedded_within: '"')

# After
job.upload(IOStreams.stream(io).format(:csv))
job.upload(io, file_name: "people.csv")
job.upload(IOStreams.path("people.txt").format(:csv))
~~~

### Uploading a query

v8 uploads an Active Record relation in one streamed query, read with IOStreams 3.0 rather than
`find_each`, and builds no models, so that uploading millions of rows does not build a model for
each one. Each value is cast as `pluck` casts it. The records are the same: the value of one column,
the id by default, or an Array of the values of several columns. Three things change. v7.2 reports
a deprecation warning, at the line that uploads the query, for each one that an upload depends on,
and still uploads the same records as v7.0.

**A block raises.** v8 raises `ArgumentError` for a block passed with a query, an Active Record
relation or a Mongoid criteria, since it uploads the values of the columns rather than what a block
returns. Write the records in the block of `upload` instead, reading the query there:

~~~ruby
# Before (deprecated)
job.upload_arel(User.where(country_code: "US")) do |user|
  user.email.downcase
end

# After
job.upload do |records|
  User.where(country_code: "US").find_each do |user|
    records << user.email.downcase
  end
end
~~~

The block of `upload` builds a model for each row, as v7 did. For a large table, upload the columns
that `perform` needs instead, and do the work there:

~~~ruby
job.upload(User.where(country_code: "US"), columns: [:email])

def perform(email)
  email.downcase
end
~~~

**Eager loading raises.** A relation that uses `includes`, `preload` or `eager_load` raises
`ArgumentError` in v8, since there are no models to load associations into. To read an association,
write the records in the block of `upload`, which loads it as v7 did:

~~~ruby
# Before (deprecated)
job.upload_arel(User.includes(:company)) do |user|
  user.company.name
end

# After
job.upload do |records|
  User.includes(:company).find_each do |user|
    records << user.company.name
  end
end
~~~

To upload the rows that have an association, join it, with `distinct` so that each row is uploaded
once, or use a subquery. Both upload the same ids as v7:

~~~ruby
# Before (deprecated)
job.upload(User.includes(:posts).where(posts: {published: true}))

# After
job.upload(User.joins(:posts).where(posts: {published: true}).distinct)
# Or
job.upload(User.where(id: Post.where(published: true).select(:user_id)))
~~~

**A column is uploaded without its reader.** v8 uploads the value that each column holds, as `pluck`
and `read_attribute` return it, rather than calling the reader of the model. They differ only where
the model overrides the reader. `normalizes`, `enum`, `serialize` and `alias_attribute` give the
same value both ways. While deprecation warnings are on, v7.2 compares them for each row until they
differ, and names the model and the column, never the values. To keep the reader's value, write the
records in the block of `upload`, which calls it, or apply the reader's logic in `perform`:

~~~ruby
class User < ActiveRecord::Base
  def nickname
    super || "none"
  end
end

# Before (deprecated), uploads "none" for a user without a nickname
job.upload(User.all, columns: [:nickname])

# After
job.upload do |records|
  User.find_each do |user|
    records << user.nickname
  end
end
~~~

v7.2 reports each of these at the line that uploads the query, once for each change, for example:

~~~
app/jobs/export_job.rb:12: warning: Rocket Job: User#nickname returns a value other than the one that its column holds, which Rocket Job 8 uploads instead, as pluck returns it, rather than calling the reader: to keep the reader's value, write the records in the block of upload, which can call it, or apply the reader's logic in perform, see https://rocketjob.reidmorrison.com/upgrading.html#upgrading-to-v72
~~~

### Call upload with a query or a range

`upload_arel`, `upload_mongo_query`, `upload_integer_range` and
`upload_integer_range_in_reverse_order`, deprecated since v6, report a deprecation warning, since v8
removes them. Call `upload` with the relation, the criteria or the range instead, which v7 and v8
both accept. A block passed with a query is deprecated too, see [Uploading a query](#uploading-a-query):

~~~ruby
# Before (deprecated)
job.upload_arel(User.where(country_code: "US"), :zip_code)
job.upload_mongo_query(User.where(state: "FL"), :zip_code)
job.upload_integer_range(1, 1_000_000)
job.upload_integer_range_in_reverse_order(1, 1_000_000)

# After
job.upload(User.where(country_code: "US"), columns: [:zip_code])
job.upload(User.where(state: "FL"), columns: [:zip_code])
job.upload(1..1_000_000)
job.upload(1_000_000..1)
~~~

A range is uploaded in the direction that it is written. `upload_integer_range(first, last)`
uploaded nothing when `last` was less than `first`, while `upload(first..last)` uploads that range
from its last id, so where the bounds are computed, check for that first. A range that excludes its
end, such as `1...100`, uploads its end in v7, but not in v8, so write it as `1..99`.

The `before_code` of an `OnDemandBatchJob` that calls one of them, as its documentation showed,
reports the warning when the job runs, and raises `NoMethodError` in v8: change it to call `upload`,
including in the jobs that are already saved, such as a scheduled one, which copies its
`before_code` to its next run.

### A second file in one input category

In v7 the workers read every record of an input category by one header row, the one that its
upload read, see `input_category.columns`. So in v7.2 a second file uploaded into an input category
with a schema, whose input already holds the records of a first file, uploads nothing when its
header row reads its columns as other fields than the first file's, or in another order. v7.1 read
the records of both files by the second file's header row, giving values to the wrong fields:

* A header row that does not match the schema raises `IOStreams::Errors::InvalidHeader`, as before.
  With the default `fieldsMatch` "exact", which needs every field in its order, a header row either
  matches the schema, and so reads the same fields in the same order, or raises it.
* A header row that matches the schema, but whose columns are other fields, or in another order, such
  as with `fieldsMatch` "equal", raises `ArgumentError`.
* A header row that the schema reads the same, such as one that differs only in the case or spaces
  of a column, or in a column that the schema skips, is uploaded as before.

~~~ruby
job.upload("people_1.csv")
job.upload("people_2.csv") # raises when its header row reads other fields
~~~

When either raises, the job keeps the records of the first file, and the header row that they are
read by.

Upload a file whose header row differs into a job of its own. Without a schema, v7.2 still stores the
header row of a second file as a record, and reads its records by the first file's header row, as v7.0
did, so give such a category a schema, or upload each file into a job of its own. v8 reads the
records of each file by its own header row.

### A category that only a subclass defines

In v7.1 a subclass that defined a category added it to the list of categories that it shared with
its parent class, so a job of the parent class had that category too, once the subclass was loaded.
In v7.2 each class holds its own list. So a Dirmon entry or an `UploadFileJob` whose job class is the
parent class, and whose properties name a category that only a subclass defines, now raises
`ArgumentError` when it builds the job, such as "Unknown Input Category: :other". Dirmon still
archives each file that it picks up for the entry, and the `UploadFileJob` that it starts for the
file fails. Name the subclass as its job class, or define the category in the parent class. Each
failed `UploadFileJob` holds its own copy of the job class and properties, so it succeeds when it is
retried once its `job_class_name` is changed to the subclass, which can be edited on the failed
job, or once the parent class defines the category. From v7.3, `bin/rails rocket_job:upgrade:check`
lists each Dirmon entry and `UploadFileJob` whose properties name a category that its job class does
not define, see [Check the database before upgrading to v8](#check-the-database-before-upgrading-to-v8).

Fix such an entry before upgrading to v8. v8 does not save a Dirmon entry or an `UploadFileJob`
whose properties name a category that its job class does not define, so Dirmon fails an entry saved
before v8 when it picks up a file for it, and leaves the file where it was found, without archiving
it or starting an `UploadFileJob` for it.

### Declare the file name of a simple job as a path

A simple job that Dirmon or an `UploadFileJob` hands a file to, through its `upload_file_name` or
`full_file_name` field, receives the path of the archived file, which holds the user name and
password of an SFTP archive directory url that has them. v7.2 shows the attributes of a job, such as in Mission
Control, with each path field shown without its credentials, see `RocketJob::Job#display_attributes`.
A field is a path when it is declared with `path: true`, or has the type `IOStreams::Path`. Declare
such a field as a path, so that it is not shown with its credentials:

~~~ruby
class ProcessFileJob < RocketJob::Job
  field :full_file_name, type: String, path: true

  def perform
    IOStreams.path(full_file_name).each(:line) { |line| puts line }
  end
end
~~~

A batch job needs no change: the file is uploaded into its input category, whose `file_name` is
shown without its credentials.

### Propose the schema of each category

The warnings name the lines of code, but not the saved documents that hold a deprecated option, such
as scheduled jobs, Dirmon entries and `UploadFileJob`s, since reading one back does not report a
warning. `RocketJob::SchemaProposal` proposes the schema that replaces the deprecated options of each
category, for both, and changes nothing. Run it from a console of the application, once its job
classes are loaded, such as with `Rails.application.eager_load!`:

~~~ruby
puts RocketJob::SchemaProposal.report
~~~

It lists each job class that defines a category with a deprecated option, each saved job that can
still run, and each Dirmon entry and `UploadFileJob` whose properties hold one, for example:

~~~
ImportJob, input category main
  Set: allowed_columns: remove, skip_unknown: false
  Set schema: {"fieldsMatch" => "partial", "fields" => [{"name" => "first_name"}, {"name" => "zip_code"}], "keyType" => "cleansed"}
  Check: A name that 7.0 cleansed from a column with letters that are not ASCII lost them, ...
~~~

Each proposal reads the files as the options did in 7.0, which is not always what they say: options
that 7.0 never applied, such as `allowed_columns` for JSON records, are removed rather than described
in the schema, and the proposal says so. It also says what to check, and when it cannot translate a
category, such as a layout with two columns that have one key, or a job that should finish first: one
that is already running, or a queued job that has uploaded a header row that the schema cannot read,
such as one with two columns that match one field, like `a` and `A`, or `FirstName` and `First Name`
for a field `first_name`. Columns that a scheduled job copied from the header row of an earlier
upload are removed, rather than read as the columns of a file without a header row. The proposal also
shows the schema to use instead, should the application have set those columns for a file without a
header row, unless they repeat a name, which a schema cannot hold.

Before applying a proposal, read a recent file of the job with it. `#dry_run` reads the first records
of a file both ways, and lists what differs, such as a key that is no longer read:

~~~ruby
proposal = ImportJob.schema_proposals.first
proposal.dry_run("/data/in/orders_20261020.csv")
# => ["Record 1: keys no longer read: [\"prnom\"]"]
~~~

Then apply it: in the job class, replace the deprecated options with the schema, and for a saved
job, Dirmon entry or `UploadFileJob`, set the same in its category, or its properties. From v7.3,
`bin/rails rocket_job:upgrade:apply` sets them in each saved job, Dirmon entry and `UploadFileJob`,
see [Change the database before upgrading to v8](#change-the-database-before-upgrading-to-v8). Mission
Control 7.1 shows and sets the schema of a category, in the job and Dirmon entry forms. Its forms
cannot clear `format_options` or `columns`, nor edit `allowed_columns`, `required_columns` or
`header_cleanser`, so a proposal that changes one of those cannot be applied there: apply it in the
job class, or from a console. A category that still holds one of them, other than the `columns` of
an input category, fails validation once it is given a schema. Mission Control 7.0 cannot set a
schema, and saving a Dirmon entry in it rebuilds the entry's properties without one.

## Upgrading to v7.1

v7.1 moves Rocket Job to IOStreams 2.2, which `bundle update rocketjob` installs. IOStreams 2.2
deprecates what IOStreams 3.0 removes, and reports a deprecation warning wherever the application uses
one of those, see
[Upgrading IOStreams to v2.2](https://iostreams.reidmorrison.com/upgrading.html#upgrading-to-v22).
Rocket Job 7.1 no longer uses any of them itself.

An application sets some of them through Rocket Job, rather than on IOStreams: a category's
`format_options`, and the options that describe the columns of a file, such as `allowed_columns`.
IOStreams does not report those that a category passes to it, so Rocket Job reports them instead, and
adds a category's `schema`, which replaces them, as IOStreams' `#schema` replaces them. The deprecated
options keep working.

A job that does not use a schema reads and writes its files as it did in v7.0, apart from these
fixes:

* An upload of a path whose streams were set with `#stream`, such as `stream(:gz)`, into a category
  with a format reads the file, where v7.0 raised or read the wrong text.
* Blank lines before the header row of a tabular file are skipped, where v7.0 took the first one as
  the header row.
* A `format: :auto` upload of a JSON or fixed width file keeps its first record, so `record_count` is
  one more than in v7.0.
* A category in the `:array` or `:hash` mode reads the header row of a file such as CSV, where v7.0
  raised, or failed every slice.

Servers running v7.0 and v7.1 can run together, but upgrade every server before giving any job,
Dirmon entry or `UploadFileJob` a schema. A v7.0 worker ignores a category's schema, so it would read
the records of such a job by the header row as it is in the file, with every value as text.

### Replace format_options with a schema

A category's `format_options` is deprecated, and replaced by its `schema`, which IOStreams uses for
every tabular format, see [Describing a file with a schema](batch.html#typed-values-with-a-schema). A
fixed width layout becomes a schema with the `width` of each field:

~~~ruby
# Before (deprecated)
input_category format:         :fixed,
               format_options: {
                 layout: [
                   {size: 10, key: "name"},
                   {size: 5, key: "zip", type: :integer}
                 ]
               }

# After
input_category format: :fixed,
               schema: {
                 "fieldsMatch" => "subset",
                 "fields"      => [
                   {"name" => "name", "type" => "string", "width" => 10, "truncate" => true},
                   {"name" => "zip", "type" => "integer", "width" => 5}
                 ]
               }
~~~

Each column of the layout is a field of the schema: its `key` is the `name`, its `size` the
`width`, and its `type` the `type`, with `"truncate" => true` on a `string` field, as a layout
truncates a longer value. The table in IOStreams'
[Moving a layout to a schema](https://iostreams.reidmorrison.com/upgrading.html#moving-a-layout-to-a-schema)
gives each of them, including fillers and `:float`. `"fieldsMatch" => "subset"` makes writing skip
the keys of a record that the layout does not list, as a layout did. Leave it out to raise
`IOStreams::Errors::InvalidHeader` for such a key instead, so that a misspelled key is not silently
left out.

A schema reads a fixed width file differently from a layout, so check each job as you move it:

* The keys of the records are the names of the fields, which are Strings. A layout with Symbol keys,
  such as `key: :name`, gave records with Symbol keys, also once a worker read the job back, so add
  `"keyType" => "symbol"` to its schema to keep them, or change `record[:name]` to `record["name"]`
  in `#perform`.
* A value that is not of the type of its field, such as letters in an `integer` field, fails its
  record with `IOStreams::Errors::InvalidValue`.
* The text is read as UTF-8, see [Text is read as UTF-8 with a schema](#text-is-read-as-utf-8-with-a-schema).
* The column options, such as `columns`, cannot be set with a schema. An input category's `columns`
  that narrowed the records of a layout to some of its keys become the fields of the schema.

A layout cannot be set with a schema, since IOStreams would reject them rather than apply one and
ignore the other.

### Replace the column options with a schema

The schema also describes the columns of a file, so the options that described them are deprecated:
an input category's `allowed_columns`, `required_columns`, `skip_unknown` and `header_cleanser`, and the
`columns` of a file without a header row, or of the output to write. So are the same options passed
to `upload`, such as `allowed_columns:`. See
[Validating columns](batch.html#validating-columns) and
[Filtering output columns](batch.html#filtering-output-columns).

~~~ruby
# Before (deprecated)
input_category  format:           :csv,
                allowed_columns:  %w[login last_login name state],
                required_columns: %w[login],
                skip_unknown:     true
output_category format: :csv, columns: %w[login last_login]

# After
input_category  format: :csv,
                schema: {
                  "fieldsMatch" => "partial",
                  "fields"      => [
                    {"name" => "login", "constraints" => {"required" => true}, "allowBlank" => true},
                    {"name" => "last_login"},
                    {"name" => "name"},
                    {"name" => "state"}
                  ]
                }
output_category format: :csv,
                schema: {
                  "fieldsMatch" => "subset",
                  "fields"      => [
                    {"name" => "login"},
                    {"name" => "last_login"}
                  ]
                }
~~~

`"allowBlank" => true` keeps a record whose `login` is blank, as `required_columns` did, which only
checked that the file had the column. Leave it out to reject such a record too.

The schema property that replaces each option, and each combination of them:

| Option                                      | With a schema
|:--------------------------------------------|:-------------
| `header_cleanser: :default`, the default    | `"keyType" => "cleansed"`, so that the keys of each record are cleansed, as before. A column that is not a field, which `"extraColumns" => "keep"` keeps, is keyed the same way.
| `allowed_columns`                           | `"fieldsMatch" => "superset"`, which accepts a file without some of the fields, as `allowed_columns` does, or `"equal"` when `required_columns` lists every allowed column.
| `allowed_columns` with `skip_unknown: true` | `"fieldsMatch" => "partial"`, which accepts a file without some of the fields, as `allowed_columns` does, or `"subset"` when `required_columns` lists every allowed column.
| `required_columns` with `allowed_columns`   | `"constraints" => {"required" => true}` with `"allowBlank" => true` on each required field, which needs the column but not a value, as `required_columns` did. Without `allowBlank`, a blank value raises too.
| `required_columns` alone                    | A field for each of them, with `"constraints" => {"required" => true}` and `"allowBlank" => true`, and `"fieldsMatch" => "subset"` with `"extraColumns" => "keep"`, which keeps the other columns of the file, after the fields, as `required_columns` did. Add `"keyType" => "cleansed"` to keep their keys cleansed, such as `last_login` for the column `Last Login`: without it they are keyed as they are in the file, so `record["last_login"]` is nil, without an error.
| `header_cleanser: :none`                    | `"fieldsMatch" => "subset"`, `"extraColumns" => "keep"` and `"fields" => []`, which keeps every column, named as it is in the file, without `keyType`.
| `columns`, for a file without a header row  | `"header" => false`, with a field for each column, in order, named as the column was, without `keyType`. A `nil` column is a field with `"skip" => true`, which holds its place.
| `format_options` with a fixed width layout  | The `width` of each field, and `"keyType" => "symbol"` when the keys of the layout are Symbols.

7.0 did not apply `allowed_columns`, `required_columns` or `skip_unknown` in three cases, so leave them
out of the schema there, rather than describe them, or the schema starts rejecting or dropping columns
that 7.0 kept:

* to JSON records, which keep every key, as they are named,
* to `columns` supplied for a file without a header row, and
* with `header_cleanser: :none`.

With `format: :auto` they applied to a CSV or PSV file but not to a JSON file, which one schema cannot
do, so choose what each kind of file needs.

A schema keeps the letters that are not ASCII in a column's name, where 7.0 removed them, so rename a
field such as `prnom`, for the column `Prénom`, to `prénom`. Otherwise `"partial"`, `"subset"` and
`"superset"` skip that column without an error.

Before applying a schema to a job, read a recent file of the job with it, and compare the records
with those that the job receives now.

With a schema, the keys of each record are the names of its fields, and the columns of the header row
are matched to them whatever their case, spaces and punctuation, rather than cleansed. So a field
named `last_login` reads the column `Last Login`, and a field named `Last Login` keeps that key.
`fieldsMatch` defaults to `"exact"`: the columns must be the fields, in order, and a column that is not
a field raises `IOStreams::Errors::InvalidHeader`. Use `"subset"` or `"partial"` to skip the other
columns, as `skip_unknown: true` did. See
[Moving the column options to a schema](https://iostreams.reidmorrison.com/upgrading.html#moving-the-column-options-to-a-schema).

The deprecated options cannot be set with a schema, and a category that sets both is not valid. An
input category's `columns` can still be set with a schema, and are not deprecated with one: `upload`
sets them to the header row read from the file, as it is in the file, which the workers match to the
fields.

### Upload modes with a schema

A category with a schema cannot use the `:array` mode, nor be uploaded with `stream_mode: :array`.
Use the default `:line` mode, in which each worker parses its lines, or `:hash` to also parse every
line when the file is uploaded, so that a file with a problem is found before it is processed. Both
upload the lines of the file, so that `#perform` receives each value as its type, such as a `Date`.

Without a schema, a category's `mode` does not change how a file is uploaded: its lines are uploaded.
`stream_mode: :array` still parses each line into an Array, as in v7.0, except that IOStreams 2.2
deprecates reading a JSON file as Arrays. For an upload of a JSON file with `stream_mode: :array`,
IOStreams reports `each(:array)` as deprecated at a line of Rocket Job (`category/input.rb`), not of
your application: use `stream_mode: :hash`, which uploads the same Hashes.

### Text is read as UTF-8 with a schema

The text of a file uploaded into a category with a schema is read as UTF-8, so letters that are not
ASCII, such as `José`, are kept, and text that is not valid UTF-8 raises
`IOStreams::Errors::InvalidEncoding`, and uploads nothing. Without a schema, a tabular upload still
removes every character that is not ASCII, as in v7.0, so moving a job to a schema keeps letters that
it used to lose. An encoding set on the path that is uploaded is used instead.

### Find the deprecated options that you use

Rocket Job reports a Ruby deprecation warning for each deprecated category option that it is given,
naming the line of the job class that defines the category, or of the call to `upload` that supplies
one, such as `allowed_columns:`, for example:

~~~
app/jobs/import_job.rb:5: warning: Rocket Job: allowed_columns:, skip_unknown: are deprecated, describe the columns of the file with schema: instead, see https://rocketjob.reidmorrison.com/upgrading.html#upgrading-to-v71
~~~

A Dirmon entry or an `UploadFileJob` whose properties hold a deprecated option reports one when it
builds its job, without the line of a job class.

An option passed to `upload`, such as `allowed_columns:`, is reported twice: by Rocket Job, at the
line that calls `upload`, and by IOStreams, since Rocket Job passes it on. Change the call to `upload`
that Rocket Job's warning names.

IOStreams also reports what Rocket Job passes on from a call to `upload` or `download`, such as a
deprecated form of a path, like `job.upload("~/in.csv")`, or a JSON file uploaded with
`stream_mode: :array`, see [Upload modes with a schema](#upload-modes-with-a-schema). Such a warning
names a line of Rocket Job, such as `lib/rocket_job/category/input.rb`, rather than of your
application, so find the call to `upload` or `download` that supplied it, and change that.

The warnings are only reported while Ruby's deprecation warnings are on, which they are in tests run
by Minitest, or with `ruby -W:deprecated` or `RUBYOPT=-W:deprecated`, so production stays quiet. A job
that was saved with a deprecated option, and is read back, does not report one. IOStreams reports its
own deprecation warnings, prefixed `IOStreams:`, for the methods and options that the application
calls on it.

### Check the paths and stream options saved in the database

IOStreams 2.2 also deprecates some forms of paths and stream options, such as a local file name that
starts with `~/`, which
[Upgrading IOStreams to v2.2](https://iostreams.reidmorrison.com/upgrading.html#upgrading-to-v22) lists.
IOStreams reports one only when the path is used, so tests seldom report those that are saved in the
database. Rocket Job passes these to IOStreams:

* the `pattern` and `archive_directory` of each Dirmon entry, and the paths in its `properties`,
* the `source_url`, `target_url`, arguments and streams of each `CopyFileJob`,
* the `upload_file_name` and `original_file_name` of each `UploadFileJob`,
* the `file_name` of each category of a batch job, and
* each field of your own of type `IOStreams::Path`.

To have IOStreams report most of them, run this in a console of the application, such as
`bin/rails console`. It reads each Dirmon entry and job, and builds its paths without opening them:

~~~ruby
Warning[:deprecated] = true

RocketJob::DirmonEntry.each do |entry|
  puts "Dirmon entry #{entry.name}:"
  IOStreams.path(entry.pattern)
  IOStreams.path(entry.archive_directory) if entry.archive_directory.present?
end

RocketJob::Job.each do |job|
  puts "#{job.class.name} #{job.id}:"
  case job
  when RocketJob::Jobs::CopyFileJob
    job.source_path if job.source_url
    job.target_path
  when RocketJob::Jobs::UploadFileJob
    job.upload_file_name
  when RocketJob::Batch
    job.input_categories.each(&:file_name)
    job.output_categories.each(&:file_name)
  end
end
~~~

Each warning follows the name of the Dirmon entry or job that holds the path. Check the paths in the
`properties` of Dirmon entries, the `original_file_name` of each `UploadFileJob`, and your own fields
by hand.

## Upgrading to v6

- Support for Ruby v3 and Rails 6.
- Major enhancements in Batch job support:
    - Direct built-in Tabular support for all input and output categories.
    - Multiple output file support, each with its own settings for:
        - Compression: GZip, Zip, BZip2 (chunked for much faster loading into Apache Spark).
        - Encryption: PGP, Symmetric Encryption.
        - File format: CSV, PSV, JSON, Fixed Format, xlsx.
- Significant error handling improvements, especially around throttle failures that used to result
  in "hanging" jobs.
- Removed use of Symbols to meet the Symbol deprecation in MongoDB and Mongoid.

### Deprecated Tabular plugins

The following plugins have been deprecated and are no longer loaded by default.

- `RocketJob::Batch::Tabular::Input`
- `RocketJob::Batch::Tabular::Output`

If your code relies on these plugins and you still want to upgrade to Rocket Job v6, add the
following require statement to any jobs that still use them:

~~~ruby
require "rocket_job/batch/tabular"
~~~

It is important to migrate away from these plugins, since they will be removed in a future release.

### Scheduled jobs

For any scheduled jobs that include the `RocketJob::Plugins::Cron` plugin, the default behavior has
changed so that the scheduled job instance is created immediately after the currently scheduled
instance starts.

To maintain the old behavior of creating the job when it fails, aborts, or completes, add the
following line to each of the applicable jobs:

~~~ruby
self.cron_after_start = false
~~~

Additionally, scheduled jobs now prevent a new one from being created when another scheduled
instance of the same job is already queued, or running with the _same_ `cron_schedule`.

To maintain the old behavior of allowing multiple instances with the same cron schedule, add the
following line to each of the applicable jobs:

~~~ruby
self.cron_singleton = false
~~~

Since scheduled jobs now implement their own singleton logic, remove the singleton plugin from any
scheduled jobs.

### Batch jobs

Rocket Job v6 replaces the array of symbols for `input_categories` and `output_categories` with an
array of `RocketJob::Category::Input` and `RocketJob::Category::Output`.

Jobs that added or modified the input or output categories need to be upgraded. For example:

~~~ruby
class MyJob < RocketJob::Job
  include RocketJob::Batch

  self.output_categories = [:main, :errors, :ignored]
end
~~~

Needs to be changed to:

~~~ruby
class MyJob < RocketJob::Job
  include RocketJob::Batch

  output_category name: :main
  output_category name: :errors
  output_category name: :ignored
end
~~~

#### slice_size, encrypt, compress

These fields have been removed from the job itself:

~~~ruby
class MyJob < RocketJob::Job
  include RocketJob::Batch

  self.slice_size = 1_000
  self.encrypt    = true
  self.compress   = true
end
~~~

They are now specified on the `input_category` as follows:

- `slice_size` just moves under `input_category`.
- `encrypt` becomes an option to `serializer`.
- `compress` is now the default for all batch jobs, so it is not needed.

If the serializer is set to `encrypt` then it is automatically compressed.

~~~ruby
class MyJob < RocketJob::Job
  include RocketJob::Batch

  input_category slice_size: 1_000, serializer: :encrypt
end
~~~

#### collect_output, collect_nil_output

The following fields have been moved from the job itself:

~~~ruby
class MyJob < RocketJob::Job
  include RocketJob::Batch

  self.collect_output     = true
  self.collect_nil_output = true
end
~~~

Into the corresponding `output_category`:

- `collect_output` no longer has any meaning. Output is collected anytime an `output_category` is
  defined.
- `collect_nil_output` is now the option `nils` on the `output_category`. It defaults to `false` so
  that by default any `nil` output from the `perform` method is not collected.

~~~ruby
class MyJob < RocketJob::Job
  include RocketJob::Batch

  output_category nils: true
end
~~~

#### Category name

For both `input_category` and `output_category`, when the `name` argument is not supplied it
defaults to `:main`. For example:

~~~ruby
class MyJob < RocketJob::Job
  include RocketJob::Batch

  input_category name: :main, serializer: :encrypt
  output_category name: :main
end
~~~

Is the same as:

~~~ruby
class MyJob < RocketJob::Job
  include RocketJob::Batch

  input_category serializer: :encrypt
  output_category
end
~~~

#### Existing and in-flight jobs

When migrating to Rocket Job v6, it is recommended to load every job and then save it back again as
part of the deployment. When the job loads it will automatically convert itself from the old schema
to the new v6 schema.

In-flight jobs should not be affected, other than it is important to shut down all running batch
servers _before_ running any new instances.

## Upgrading to v3

V3 replaces MongoMapper with Mongoid, which supports the latest MongoDB Ruby client driver.

### Mongo config file

Replace `mongo.yml` with `mongoid.yml`. Start with the sample
[mongoid.yml](https://github.com/reidmorrison/rocketjob/blob/main/test/config/mongoid.yml).

Note: the `rocketjob` and `rocketjob_slices` clients in the above `mongoid.yml` file are both
required.

### Other changes

Arguments are no longer supported. Use fields for defining all named arguments for a job.

Replace usages of `rocket_job do` to set default values:

~~~ruby
rocket_job do |job|
  job.priority = 25
end
~~~

With:

~~~ruby
self.priority = 25
~~~

Replace `key` with `field` when adding attributes to a job:

~~~ruby
key :inquiry_defaults, Hash
~~~

With:

~~~ruby
field :inquiry_defaults, type: Hash, default: {}
~~~

Replace usage of `public_rocket_job_properties` with the `user_editable` option:

~~~ruby
field :priority, type: Integer, default: 50, user_editable: true
~~~

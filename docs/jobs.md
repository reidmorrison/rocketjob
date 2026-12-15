---
layout: default
title: Included Jobs
description: >-
  The jobs that ship with the gem: housekeeping, directory monitoring, file copy and
  conversion, upload, and running ad-hoc Ruby on demand.
---

**Contents**

* TOC
{:toc}

Rocket Job ships with a set of ready-to-run jobs for common tasks: cleaning out old jobs, monitoring
directories for new files, copying and converting files, running ad-hoc Ruby code, and re-encrypting
data. They all live under the `RocketJob::Jobs` namespace and are themselves ordinary jobs, so they
can be scheduled, prioritized, retried, and managed through
[Mission Control](mission_control.html) like any other job.

This page covers each one, what it does, and how to create it. For the underlying concepts (fields,
state machine, scheduling, retries) see the [Programmer's Guide](guide.html); for parallel file
processing see the [Batch Guide](batch.html).

## Housekeeping Job

`RocketJob::Jobs::HousekeepingJob` removes old jobs so they do not accumulate and consume MongoDB
storage. This matters most for jobs that set `self.destroy_on_complete = false` (so they remain after
finishing) and for failed or aborted jobs, which are never destroyed automatically.

Retention is configured separately per state, so for example completed jobs can be cleaned up sooner
than failed jobs that may still need investigation. A retention of `nil` means "keep forever".

| State     | Default retention |
|:----------|:------------------|
| Aborted   | 7 days            |
| Completed | 7 days            |
| Failed    | 14 days           |
| Paused    | never (`nil`)     |
| Queued    | never (`nil`)     |

A queued job is removed only once it has been due to run for longer than `queued_retention`, so a job
whose `run_at` is still in the future, such as the next run of a
[scheduled job](guide.html#scheduled-jobs), is never removed.

A job whose class the server that runs the housekeeping job does not load, such as a class that a
release removed, or a job of another application that shares the database, is kept, with a warning,
since its slices cannot be found without its class.

The job uses the [Cron](guide.html#scheduled-jobs) plugin and runs every 15 minutes. Rocket Job does
not create it: create it once in each environment. Creating another while one with the same
`cron_schedule` is queued, running, failed, or paused fails validation, but one with a different
`cron_schedule` is created beside it.

Create it with the defaults:

~~~ruby
RocketJob::Jobs::HousekeepingJob.create!
~~~

Create it with the default values shown explicitly, so they can be adjusted:

~~~ruby
RocketJob::Jobs::HousekeepingJob.create!(
  aborted_retention:   7.days,
  completed_retention: 7.days,
  failed_retention:    14.days,
  paused_retention:    nil,
  queued_retention:    nil
)
~~~

Remove aborted jobs after 1 day, completed jobs after 30 minutes, and never remove failed jobs:

~~~ruby
RocketJob::Jobs::HousekeepingJob.create!(
  aborted_retention:   1.day,
  completed_retention: 30.minutes,
  failed_retention:    nil
)
~~~

In addition to removing old jobs, the housekeeping job cleans up after servers that have died without
shutting down cleanly. When `destroy_zombies` is `true` (the default) it destroys zombie `Server`
records and requeues any jobs whose worker disappeared along with its server, so that work is not lost.
Set `destroy_zombies: false` to disable this.

~~~ruby
RocketJob::Jobs::HousekeepingJob.create!(destroy_zombies: false)
~~~

## Dirmon Job

`RocketJob::Jobs::DirmonJob` (Directory Monitor) watches one or more directories for new files and
starts a job to process each file as it arrives. It scans every 5 minutes by default, waits for each
file to stop growing before acting on it (so partially-uploaded files are not processed), and archives
files once handled.

Dirmon is driven by `RocketJob::DirmonEntry` records that describe what to watch and which job to
start. Because directory monitoring is a feature in its own right, with its own Mission Control
screens, it has a dedicated page: see the [Directory Monitoring guide](dirmon.html) for the full story.

Start Dirmon for the first time:

~~~ruby
RocketJob::Jobs::DirmonJob.create!
~~~

If a `DirmonJob` with the same `cron_schedule` is already queued, running, failed, or paused,
`create!` raises `Mongoid::Errors::Validations`:

~~~
message:
  Validation of RocketJob::Jobs::DirmonJob failed.
summary:
  The following errors were found: State Another instance of RocketJob::Jobs::DirmonJob is already queued, running, failed, or paused with the same cron schedule: */5 * * * * UTC
resolution:
  Try persisting the document with valid data or remove the validations.
~~~

Use `create` (without the bang) to start it only if one is not already present:

~~~ruby
RocketJob::Jobs::DirmonJob.create
~~~

The check compares schedules only: a `DirmonJob` with a different `cron_schedule` is created beside
the first, and both then scan every entry. So to change the scan interval of a `DirmonJob` that is
already queued, change its `cron_schedule` rather than create another. No `DirmonJob` is queued while
it scans, so change it once the scan is done. To scan every minute instead of every 5:

~~~ruby
job = RocketJob::Jobs::DirmonJob.queued.first
job.update_attributes!(cron_schedule: "*/1 * * * * UTC") if job
~~~

Or supply the `cron_schedule` when starting Dirmon for the first time:

~~~ruby
RocketJob::Jobs::DirmonJob.create!(cron_schedule: "*/1 * * * * UTC")
~~~

## Conversion Job

`RocketJob::Jobs::ConversionJob` converts a file from one tabular format to another: CSV, JSON, PSV,
and xlsx. It is a [batch](batch.html) job, so even very large files are converted in parallel across
workers. Compression and archive formats (`.gz`, `.zip`, and so on) are detected automatically from
the file name, and the source can be a local path or a remote URL.

Both the input and output categories use `format: :auto`, which infers the format from each file's
extension.

Convert a CSV file to JSON:

~~~ruby
job = RocketJob::Jobs::ConversionJob.new
job.input_category.file_name  = "data.csv"
job.output_category.file_name = "data.json"
job.save!
~~~

Convert JSON to PSV and compress the output with GZip. A CSV, PSV or fixed width output file is
written by the `schema` of the output category, whose fields are its columns, in order:

~~~ruby
job = RocketJob::Jobs::ConversionJob.new
job.input_category.file_name  = "data.json"
job.output_category.file_name = "data.psv.gz"
job.output_category.schema    = {
  "fields" => [
    {"name" => "name"},
    {"name" => "city"}
  ]
}
job.save!
~~~

Read a zipped CSV file from a remote website and write a GZipped JSON file:

~~~ruby
job = RocketJob::Jobs::ConversionJob.new
job.input_category.file_name  = "https://example.org/file.zip"
job.output_category.file_name = "data.json.gz"
job.save!
~~~

Convert a CSV file that Excel saved on Windows, in Windows-1252, to JSON, which is written in UTF-8.
The `encoding` of the output category writes the output file in another encoding the same way:

~~~ruby
job = RocketJob::Jobs::ConversionJob.new
job.input_category.file_name  = "legacy.csv"
job.input_category.encoding   = "Windows-1252"
job.output_category.file_name = "data.json"
job.save!
~~~

## Copy File Job

`RocketJob::Jobs::CopyFileJob` copies a file from a source to a target, where each can be a local path,
a URL, or any location supported by [IOStreams](https://iostreams.reidmorrison.com) (SFTP, S3,
HTTP, and more). It is commonly used to push a finished output file to an SFTP server or object store.

Because it includes the [Retry](guide.html#automatic-retry) plugin, a failed copy is retried
automatically up to 10 times, which is useful given that remote transfers are prone to transient
failures.

Upload a file to an SFTP server:

~~~ruby
RocketJob::Jobs::CopyFileJob.create!(
  source_url:  "/exports/uploads/important.csv.pgp",
  target_url:  "sftp://sftp.example.org/uploads/important.csv.pgp",
  target_args: {
    username:           "Jack",
    encrypted_password: SymmetricEncryption.encrypt("OpenSesame"),
    ssh_options:        {
      IdentityFile: "~/.ssh/secondary"
    }
  }
)
~~~

The `source_streams` and `target_streams` options apply IOStreams transformations (such as
compression or encryption) on the way through, and `source_args` / `target_args` pass options to the
underlying source and target. When the Symmetric Encryption gem is installed, any argument whose key
starts with `encrypted_`, such as `encrypted_password` above, is decrypted before use, under its name
without the prefix. When the Secret Config gem is installed, any argument whose key starts with
`secret_config_` is looked up via [Secret Config](https://config.reidmorrison.com) the same way, such
as `secret_config_password: "sftp/password"`. Any other argument, such as a plain `password`, is
stored in the job as given, in the clear, and the job is kept after it completes.

A file is copied byte for byte, unless `source_encoding` or `target_encoding` is set, which converts
its text from the encoding of the source to that of the target. When only one is set, the other is
UTF-8. The text is read and written through the streams that the file names select, unless
`source_streams` or `target_streams` is set, so a `.gz` source is decompressed before its text is
converted. For example, to send a file that Excel saved in Windows-1252 to a partner who requires UTF-8:

~~~ruby
RocketJob::Jobs::CopyFileJob.create!(
  source_url:      "/exports/prices.csv",
  source_encoding: "Windows-1252",
  target_url:      "sftp://sftp.example.org/uploads/prices.csv"
)
~~~

When the text is converted, it is also converted from the format that the source's file name gives
to the format that the target's gives, such as from CSV to JSON for a source of `prices.csv` and a
target of `prices.json`. To keep the format, give the target the same extension as the source. A copy
without an encoding copies the bytes as they are, unless both `source_streams` and `target_streams`
are set without the `none` stream that they default to, which converts the format too.

Instead of a `source_url`, raw data can be supplied directly with `source_data` (limited to about
15 MB after compression):

~~~ruby
RocketJob::Jobs::CopyFileJob.create!(
  source_data: "id,name\n1,Jack\n",
  target_url:  "s3://example-bucket/people.csv"
)
~~~

## Upload File Job

`RocketJob::Jobs::UploadFileJob` uploads a single file into another job and then starts that job. It is
the mechanism [Dirmon](dirmon.html) uses to feed an arriving file into the job that should process it,
but it can be used directly with any job class.

The target job must be a `RocketJob::Job` and must accept the file in one of three ways: by
implementing `#upload` (the usual case for batch jobs), or by having an `upload_file_name` or
`full_file_name` field that the path is assigned to. Declare such a field with `path: true`, such as
`field :full_file_name, type: String, path: true`, so that a url with credentials is shown without
them, see `RocketJob::Job#display_attributes`.

~~~ruby
RocketJob::Jobs::UploadFileJob.create!(
  job_class_name:   "MyProcessFileJob",
  upload_file_name: "/incoming/orders.csv",
  properties:       {description: "Orders for today"}
)
~~~

`properties` is a hash of fields to set on the created job; each key must correspond to a writable
field on that job class, or validation fails. `original_file_name` can be supplied so the job sees the
original name (and its file extension, which drives format detection) even when the path on disk is a
temporary name: it is passed to `#upload` as `file_name:` when `#upload` takes that keyword argument,
as that of a batch job does. If anything goes wrong during the upload, the partially-populated
downstream job is cleaned up so no half-uploaded job is left behind.

With a `job_id`, the id to give the job, which Dirmon always sets, the file is uploaded only once,
also when the upload job runs again, such as after its server was killed, or when it is retried: a
run first removes what an earlier run uploaded before it stopped, and once the job is saved, a run
completes, with a warning, without uploading the file again.

## On Demand Job

`RocketJob::Jobs::OnDemandJob` runs a snippet of Ruby supplied as a string at create time, without
having to write and deploy a dedicated job class. It is ideal for one-off fixes, data cleanups, and
maintenance tasks that should run through the same queue, scheduling, and Mission Control machinery as
everything else.

The `code` field holds the Ruby to run; it becomes the body of the job's `perform` method. Its syntax
is checked when the job is saved, without running it, so a syntax error is caught immediately rather
than at run time, with a validation error that names it and its line. The job keeps
itself after completion (`destroy_on_complete = false`), and it includes the
[Cron](guide.html#scheduled-jobs) and [Retry](guide.html#automatic-retry) plugins.

Run some code once:

~~~ruby
code = <<~CODE
  User.unscoped.order("updated_at DESC").each do |user|
    user.cleanse_attributes!
    user.save!
  end
CODE

RocketJob::Jobs::OnDemandJob.create!(
  code:        code,
  description: "Cleanse users"
)
~~~

Test the code inline in a console before queuing it:

~~~ruby
job = RocketJob::Jobs::OnDemandJob.new(code: code, description: "cleanse users")
job.perform_now
~~~

Pass input data, available inside the code as the `data` hash. Use string keys only, not symbols:

~~~ruby
code = <<~CODE
  puts data["a"] * data["b"]
CODE

RocketJob::Jobs::OnDemandJob.create!(
  code: code,
  data: {"a" => 10, "b" => 2}
)
~~~

Retain a result by writing it back into `data`, which is persisted on the job:

~~~ruby
code = <<~CODE
  data["result"] = data["a"] * data["b"]
CODE

RocketJob::Jobs::OnDemandJob.create!(
  code: code,
  data: {"a" => 10, "b" => 2}
)
~~~

Schedule it to run nightly at 2am Eastern:

~~~ruby
RocketJob::Jobs::OnDemandJob.create!(
  cron_schedule: "0 2 * * * America/New_York",
  code:          code
)
~~~

Change the priority, description, or retry behavior like any other job:

~~~ruby
RocketJob::Jobs::OnDemandJob.create!(
  code:        code,
  description: "Cleanse users",
  priority:    30,
  retry_limit: 5
)
~~~

## On Demand Batch Job

`RocketJob::Jobs::OnDemandBatchJob` is the [batch](batch.html) counterpart to the On Demand Job: the
supplied `code` runs once per record, in parallel across workers. It is the standard tool for data
correction or cleansing over a large set of rows.

The `code` field is compiled into `perform(row)` and runs for every record. Optional `before_code` and
`after_code` fields run once, before and after the batch; `before_code` is typically used to upload the
records to process. As with `OnDemandJob`, the syntax of all of the code is checked when the job is
saved, without running it. `before_code` and `after_code` are checked as they run, in the job itself
rather than within a method, so code that Ruby rejects only within a method, such as a class
definition, is accepted in them.

Upload an Active Record relation and process each row by its id. Uploading a relation automatically
sets `record_count`:

~~~ruby
code = <<~CODE
  if user = User.find(row)
    user.cleanse_attributes!
    user.save(validate: false)
  end
CODE

job = RocketJob::Jobs::OnDemandBatchJob.new(code: code, description: "cleanse users")
job.upload(User.unscoped.order("updated_at DESC"))
job.save!
~~~

Test against a subset directly in a console, then clean up the temporary slice collection:

~~~ruby
job = RocketJob::Jobs::OnDemandBatchJob.new(code: code, description: "cleanse users")
job.upload(User.unscoped.order("updated_at DESC").limit(100))
job.perform_now
job.cleanup!
~~~

Output is not collected by default. Call `#add_output_category` to keep it, and set batch options such as
the [worker throttle](batch.html#throttling-concurrent-workers) and priority:

~~~ruby
job = RocketJob::Jobs::OnDemandBatchJob.new(
  description:              "Fix data",
  code:                     code,
  throttle_running_workers: 5,
  priority:                 30
)
job.add_output_category
job.save!
~~~

Move the upload into `before_code` so the whole job, including how it loads its records, is described
in one `create!`:

~~~ruby
before_code = <<~CODE
  upload(User.unscoped.order("updated_at DESC"))
CODE

code = <<~CODE
  if user = User.find(row)
    user.cleanse_attributes!
    user.save(validate: false)
  end
CODE

RocketJob::Jobs::OnDemandBatchJob.create!(
  before_code: before_code,
  code:        code,
  description: "cleanse users"
)
~~~

`OnDemandBatchJob` also mixes in [Batch::Statistics](batch.html#gathering-statistics), so counters incremented in
the code are aggregated and visible on the completed job.

## Re-Encrypt Job

`RocketJob::Jobs::ReEncrypt::RelationalJob` re-encrypts every `encrypted_` column in a relational
database, rotating data to the current
[Symmetric Encryption](https://encryption.reidmorrison.com) key. It is a batch job
that works directly against table and column names rather than models, so it covers tables whose
models have been removed and picks up new `encrypted_` columns automatically.

It is only defined when Active Record is loaded. Calling `start` inspects the schema and queues one
job per table that has encrypted columns:

~~~ruby
RocketJob::Jobs::ReEncrypt::RelationalJob.start
~~~

Because it discovers columns by name, any table with an `encrypted_` column is processed, including
temporary or non-application tables. Each table is processed in id ranges. Each value is encrypted
again with the current key, compressed when it was, and with a random IV when it had one. A value
that was encrypted without a random IV, so that it can be queried, is encrypted again without one,
also under an authenticated cipher such as `aes-256-gcm`, which keeps the IV of every value in its
header. A value is written back only when it changed, as a value with a random IV always does.
Since the job runs against a live database, each encrypted column of a row is updated only while it
still holds the value that the job read: a column that the application changed in the meantime keeps
its new value, and is logged and skipped, while the other columns of the row are encrypted again.

Each job class finds the encrypted columns once in each process, the first time that it needs them, and
keeps them. After a migration adds an encrypted column, restart the servers, and in a console that was
already open call `reset_encrypted_columns` on the job class before its `start`, such as
`RocketJob::Jobs::ReEncrypt::RelationalJob.reset_encrypted_columns`.

## Internal and testing jobs

A few jobs ship with Rocket Job for internal use and benchmarking rather than for direct use in an
application:

* `RocketJob::Jobs::ActiveJob` wraps an Active Job so it can run on Rocket Job through the Active Job
  adapter. It is not created directly. Each entry logged while it runs is tagged with the class of
  the Active Job as `job_class` and the id that Active Job gave the job as `job_id`, as Active Job
  tags the entries that the job logs itself, and with its own id as `provider_job_id`.
* `RocketJob::Jobs::SimpleJob` and `RocketJob::Jobs::PerformanceJob` are no-op jobs (simple and batch,
  respectively) used to benchmark throughput. They are driven by `bin/rocketjob_perf` and
  `bin/rocketjob_batch_perf`.

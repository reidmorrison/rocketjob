---
layout: default
title: Directory Monitoring
description: >-
  Watching directories for new files and starting a job for each one: how a scan
  works, creating entries, how the file reaches the job, and archiving.
---

**Contents**

* TOC
{:toc}

Watching a directory for new files and kicking off a job to process each one is one of the most
common tasks in any batch processing system. Almost every team ends up writing it themselves, along
with all the awkward parts: detecting when a file has finished uploading, archiving it so it is not
picked up twice, retrying after failures, and securing which directories may be read.

Rocket Job ships this as a built-in feature called **Dirmon** (Directory Monitor). Because it is part
of Rocket Job it also comes with a full management screen in
[Rocket Job Mission Control](mission_control.html), the web UI, so files, schedules, and failures can
be managed without writing or deploying any code.

Dirmon is driven by two pieces:

* `RocketJob::Jobs::DirmonJob` is a scheduled job that scans the configured directories on a fixed
  interval (every 5 minutes by default).
* `RocketJob::DirmonEntry` is a persisted record describing *one* thing to watch: a path pattern, the
  job class to start, where to archive processed files, and any fields to set on that job.

The key idea is that **a `DirmonEntry` can populate the fields of the job it starts**. A new file is
not just handed to a job: the entry decides which job class runs and pre-sets its fields. That is what
makes Dirmon able to launch any user-defined or built-in job, fully configured, for each incoming
file.

## Why per-entry job fields matter

A very common deployment looks like this: customers upload files over SFTP, each into their own
account-specific directory. The files all need the same processing, but the job needs to know *which
account* a file belongs to, and often a few other details such as an email address to notify when the
output is ready for pickup.

With Dirmon this is solved by creating one `DirmonEntry` per account. Each entry watches that account's
directory and sets the account-specific fields on the job through its `properties` hash:

~~~ruby
class CustomerImportJob < RocketJob::Job
  include RocketJob::Batch

  # Keep the job after completion so the output file can be downloaded.
  self.destroy_on_complete = false

  # Account that owns this file. Set per DirmonEntry.
  # `user_editable: true` also makes it editable in Mission Control.
  field :account_id, type: Integer, user_editable: true

  # Where to send the "your file is ready" notification.
  field :notify_email, type: String, user_editable: true

  input_category serializer: :encrypt
  output_category

  after_batch :notify_when_ready

  # Called once per record, spread across all available workers.
  def perform(row)
    Importer.new(account_id: account_id).transform(row)
  end

  private

  def notify_when_ready
    CustomerMailer.import_complete(notify_email, id).deliver_later if notify_email
  end
end
~~~

Create one entry per account, each setting the fields specific to that account:

~~~ruby
RocketJob::DirmonEntry.create!(
  name:              "ACME customer imports",
  pattern:           "/var/sftp/acme/incoming/*.csv",
  job_class_name:    "CustomerImportJob",
  archive_directory: "/var/sftp/acme/archive",
  properties:        {
    account_id:   42,
    notify_email: "ops@acme.example.com",
    priority:     25
  }
).enable!

RocketJob::DirmonEntry.create!(
  name:              "Globex customer imports",
  pattern:           "/var/sftp/globex/incoming/*.csv",
  job_class_name:    "CustomerImportJob",
  archive_directory: "/var/sftp/globex/archive",
  properties:        {
    account_id:   77,
    notify_email: "files@globex.example.com"
  }
).enable!
~~~

Now any file dropped into `/var/sftp/acme/incoming` starts a `CustomerImportJob` with `account_id`
`42` and the ACME notification address, while files for Globex start the same job scoped to their own
account. The processing code is written once; the per-account context comes from the entry.

The `properties` hash can set **any field on the target job that has a writer**, including the
built-in fields such as `priority`, `description`, and `run_at`, as well as the batch
`input_categories` / `output_categories`. Setting a value for a field the job does not define is
rejected by validation, so a typo fails fast when the entry is saved rather than silently doing
nothing.

For example, when one partner sends files in Windows-1252, set the `encoding` of the input category
for that partner's entry only, and the job converts its files to UTF-8:

~~~ruby
properties: {
  input_categories: [{name: "main", encoding: "Windows-1252"}]
}
~~~

> Fields that should also be editable from the Mission Control web UI must be declared with
> `user_editable: true`, as shown above. Setting `properties` programmatically does not require it.

## How a scan works

`DirmonJob` does not start a job the instant a file appears, because the file may still be uploading.
Instead it waits for the file to stabilize:

1. On each run it lists the files matching every enabled entry's `pattern`.
2. A newly seen file's size is recorded and carried forward to the next run.
3. On the next run, if the file's size is unchanged, it is considered complete and its job is started.
   If the size changed, it is recorded again and rechecked on the following run.

This means a file is normally picked up one scan interval after it finishes uploading. Object stores
are a special case: on stores where partial files are not visible until the upload completes (such as
Amazon S3), the file is processed on the first scan that sees it, with no stabilization wait.

When a file is ready, Dirmon archives it first and then starts the job, so the same file can never be
picked up twice (see [Archiving](#archiving)).

A file that is removed after a scan finds it, for example by another process, is skipped with a log
message, whichever storage it is on, rather than failing its entry.

## Creating a DirmonEntry

~~~ruby
entry = RocketJob::DirmonEntry.create!(
  name:              "Daily price feed",
  pattern:           "/data/prices/*.csv",
  job_class_name:    "PriceFeedJob",
  archive_directory: "/data/prices/archive",
  properties:        { priority: 30 }
)
~~~

The fields of `DirmonEntry`:

* **`pattern`** (required, String)
  A path glob used to find files. Standard `Dir.glob` wildcards apply, evaluated through
  [IOStreams](https://iostreams.reidmorrison.com) so local paths and remote paths (SFTP, S3,
  and so on) are supported. Examples:
    * `input_files/process1/*.csv`
    * `input_files/process2/**/*` (all files, recursively)
    * `input_files/process2/*.{csv,txt}` (multiple extensions)
  If the pattern contains no `*`, it is treated as an exact file name. Patterns are unique across all
  entries, which helps prevent two entries from claiming the same files. A url pattern with a `.` or
  `..` directory, also percent-encoded, such as `sftp://sftp.example.org/in/../secret/*.csv`, is not
  valid, since a store such as SFTP has no real paths that resolve them. A local pattern can have
  them, since its files are compared by their real paths.
  A local file that the pattern matches and that is itself a symbolic link is skipped, with a warning
  that names it, since it can refer to a file anywhere: move or copy a file into a watched directory
  rather than link it there. The files of a directory that is reached through a symbolic link, such
  as a watched directory that is itself a link, are still processed.

* **`job_class_name`** (required, String)
  Name of the job class to start for each matching file. The class must be defined, inherit from
  `RocketJob::Job`, and be able to receive the file, see
  [How the file reaches the job](#how-the-file-reaches-the-job).

* **`archive_directory`** (required, String, defaults to `archive`)
  Where matching files are moved before their job is started. See [Archiving](#archiving).

* **`properties`** (Hash, defaults to `{}`)
  Fields to set on the job that is started, as described in
  [Why per-entry job fields matter](#why-per-entry-job-fields-matter).

* **`name`** (String, optional but recommended)
  A human-readable label used to identify the entry in Mission Control. A name, when given, must be
  unique; any number of entries can leave it out.

## Watching an SFTP directory

A pattern can name a directory on an SFTP server, such as `sftp://sftp.example.org/inbound/*.csv`.
Keep the credentials that log in to the server on each host that runs Rocket Job servers, rather than
in the pattern. Dirmon, and the job that reads each file, reach the server through
[IOStreams](https://iostreams.reidmorrison.com/path.html#sftp-sftp), with OpenSSH's `sftp` program and the
`net-sftp` gem, which both read the `~/.ssh/config` of the user that runs the server:

~~~
Host sftp.example.org
  User         acme
  IdentityFile ~/.ssh/acme_ed25519
~~~

Add the server's host key to that user's `~/.ssh/known_hosts`, such as with `ssh-keyscan`, since
IOStreams does not log in to a server whose key it does not know. Dirmon lists and archives the files
with the `net-sftp` gem, so add it to the application's `Gemfile`, with the `ed25519` and
`bcrypt_pbkdf` gems for an ed25519 key, as the
[IOStreams SFTP section](https://iostreams.reidmorrison.com/path.html#sftp-sftp) describes.

A user name and password written in the pattern, such as
`sftp://acme:secret@sftp.example.org/inbound/*.csv`, are saved in MongoDB with the entry, and, with
an `archive_directory` relative to the pattern, in the path of each archived file that its job
reads, see [How the file reaches the job](#how-the-file-reaches-the-job). The logs show the paths
without them, and so does Mission Control, in a field declared with `path: true`, but anyone who can
read the database can read them. Dirmon has no other place to keep a password, so log in with a key
instead.

## Enabling and disabling entries

A new `DirmonEntry` starts in the `pending` state and is **not** scanned until it is enabled. This is
deliberate: an entry can be reviewed before it goes live.

~~~ruby
entry.enable!     # pending/disabled/failed -> enabled
entry.disable!    # enabled/failed -> disabled
~~~

The states are:

* **`pending`** – newly created, not yet scanned.
* **`enabled`** – actively scanned by `DirmonJob`.
* **`disabled`** – manually paused.
* **`failed`** – an error occurred while processing the entry (for example a security violation or an
  unreadable path), or its storage has been unavailable for too long (see
  [High availability](#high-availability)). The entry is removed from scanning until it is
  re-enabled. The cause is stored in the entry's embedded `exception`.

A snapshot of how many entries are in each state:

~~~ruby
RocketJob::DirmonEntry.counts_by_state
# => { pending: 1, enabled: 37, disabled: 3, failed: 1 }
~~~

## How the file reaches the job

When a file stabilizes, Dirmon archives it and enqueues a `RocketJob::Jobs::UploadFileJob`, which
builds the target job from the entry's `properties` and then hands the archived file to it. How the
file is delivered depends on what the job supports:

* **Batch jobs** (`include RocketJob::Batch`) implement `#upload`, so the file's contents are uploaded
  directly into the job's input, split into slices, and processed in parallel. This is the usual case
  for file processing.
* **Simple jobs** can instead declare an `upload_file_name` or `full_file_name` field; the absolute
  path of the archived file is assigned to it, leaving the job to open and read the file itself.
  Declare it with `path: true`, such as `field :full_file_name, type: String, path: true`, since the
  path holds the user name and password of an SFTP archive directory that has them, and Mission
  Control shows a path field without them. A simple job can also implement `#upload` itself, such as
  `def upload(path)`, which receives the archived file, and its original name as `file_name:` when
  it takes that keyword argument, as the `#upload` of a batch job does.

A job that has neither `#upload` nor one of those fields cannot be used as a Dirmon target, and an
entry for it is not valid. When the class changes after the entry is saved, so that it can no
longer receive a file, Dirmon fails the entry and leaves the file where it is.

## Archiving

Before a job is started, the file is **moved** to the entry's `archive_directory`. Moving first
guarantees the file is out of the watched path before processing begins, so it cannot be discovered
again on a later scan. The archived file name is prefixed with the downstream job's id, which ties the
stored file to the job that processed it.

* If `archive_directory` is an **absolute** path, files are moved there directly.
* If it is a **relative** path, it is resolved relative to the directory the file was found in, and any
  sub-directory structure under the pattern is preserved.
* If left unset it defaults to a directory named `archive`.

A pattern that matches the archive, such as `/data/in/**/*`, skips the files in it, and in every
directory within it: those within a directory named as a relative `archive_directory` below the
directory that the pattern starts in, such as `/data/in/archive/2026/orders.csv`, or within an
absolute one. A relative `archive_directory` that starts with `..`, such as `../archive`, is named
without it: the pattern `/data/in/**/*` archives `/data/in/east/orders.csv` in `/data/in/archive`,
and skips the files there. A directory with the same name above where the pattern starts, such as
`archive` in `/srv/archive/incoming/*.csv`, does not skip its files, and nor does a file or directory
whose name only starts with the same characters, such as `archived_orders.csv`.

The file must be in a directory that the Dirmon process can write to, since moving a file changes its
directory. A file in a directory that cannot be written to is skipped, with a warning.

A file's name can hold any characters, including a name that is not valid UTF-8, such as `café.csv` written
in Latin-1 by a Windows program to a Linux file system. MongoDB only stores UTF-8, so such a file is archived
under its name with each byte that is not valid UTF-8 replaced by `�` (U+FFFD), such as
`<job id>_caf�.csv`. The upload job's original file name, and its description, show each such byte as
`\xHH`, such as `caf\xE9.csv`.

## Security: restricting which paths may be read

A `pattern` can point anywhere the process user can read, so Dirmon supports an allow-list of root
paths. When any paths are registered, every resolved file must live under one of them or it is skipped
and a warning is logged. A file must be within the directory itself: `/var/sftp` does not admit
`/var/sftp_old`.

~~~ruby
# In an initializer, not via the web UI, so it cannot be tampered with.
RocketJob::DirmonEntry.add_whitelist_path("/var/sftp")

RocketJob::DirmonEntry.get_whitelist_paths
# => ["/var/sftp"]

RocketJob::DirmonEntry.delete_whitelist_path("/var/sftp")
~~~

Notes:

* If no paths are registered, the check is skipped entirely.
* Registering a path confirms it exists (`realpath` is resolved), and raises
  `IOStreams::Errors::NotFound` when it does not, so absolute paths are recommended. Relative paths
  are accepted but are not considered safe, since they can be manipulated.
* These should be set in application code (an initializer), not made editable in the web UI.

## Starting the directory monitor

Dirmon scanning is itself a scheduled Rocket Job, so it must be started once per installation:

~~~ruby
RocketJob::Jobs::DirmonJob.create!
~~~

`DirmonJob` is a [cron job](guide.html) that runs every 5 minutes (`*/5 * * * * UTC`) at priority 30.
Override either when creating it:

~~~ruby
RocketJob::Jobs::DirmonJob.create!(
  cron_schedule: "*/1 * * * * UTC",
  priority:      25
)
~~~

The schedule and priority of the queued `DirmonJob` can be changed afterwards, either from Mission
Control or in code. A change to a `DirmonJob` that is running a scan is lost, since the scan schedules
its next run with the schedule and priority that it started with, and no `DirmonJob` is queued until
the scan is done, so change it then:

~~~ruby
job = RocketJob::Jobs::DirmonJob.queued.first
job.update_attributes(cron_schedule: "*/5 * * * * UTC", priority: 20) if job
~~~

Starting a second `DirmonJob` with the same `cron_schedule` while one is queued, running, failed, or
paused is rejected with a validation error, so it is safe to call `create!` from deploy automation
guarded by a rescue, or use the non-raising `create`. The check compares schedules only: a `DirmonJob`
with a different schedule is created beside the first, and both then scan every entry. So once its
schedule has been changed, deploy automation must create the `DirmonJob` with that schedule, and to
give Dirmon another schedule, change the schedule of the queued `DirmonJob` as above, or destroy it
before creating one with the new schedule.

## High availability

`DirmonJob` has no dedicated process and no single point of failure. After each scan completes it
schedules the next instance of itself and then destroys the current one. Because Rocket Job picks any
available worker for the next run, scanning continues even as individual workers and containers come
and go. Since each run schedules the next only once it finishes, one `DirmonJob` is queued or running
at a time, unless another was created with a different schedule, see
[Starting the directory monitor](#starting-the-directory-monitor).

If a scan raises an exception, such as for a pattern whose storage cannot list its files (an
`https://` url), or needs a gem that is not installed (`aws-sdk-s3` for an `s3://` url), the
responsible `DirmonEntry` is moved to the `failed` state with the exception recorded, so the rest of
the entries keep working and the failure can be investigated and re-enabled from Mission Control. A
file that was removed after it was found is not a failure: it is skipped. So is a file that Dirmon may not move, such as one in a directory that it cannot write to,
also when that directory denies the creation of a relative archive directory within it, whichever
storage it is on: a warning is logged, the file is left where it is, and it is tried again on the next
scan. A move on S3 or SFTP, from one store to another, or to another local file system, copies the
file before it deletes it, so a file that Dirmon may not delete is copied, and the copy deleted, on
every scan until its permissions are fixed. A missing archive location, such as an S3 bucket that does
not exist, or an archive directory that exists but that Dirmon may not write to, still fails the
entry.

An entry whose storage cannot be reached, such as an SFTP server that is restarting
(`IOStreams::Errors::Unavailable`), is not failed straight away. A warning is logged and the entry is
scanned again on the next run, so it recovers on its own once the storage is back. Only once its
storage has been unavailable for longer than `max_unavailable_seconds`, an hour by default, is the
entry failed, since by then the cause may not be temporary, such as a server that stays down. A host
name that does not exist, such as a mistyped one, is not reported as unavailable, so it fails the entry
on the first scan. A host that only resolves over a VPN therefore fails its entry while the VPN is down.
Re-enabling the entry starts a new period.

~~~ruby
# In an initializer: allow the storage of an entry to be unavailable for up to 2 hours.
RocketJob::DirmonEntry.max_unavailable_seconds = 2 * 60 * 60

# Or fail an entry the first time its storage is unavailable, as before.
RocketJob::DirmonEntry.max_unavailable_seconds = 0
~~~

## Managing Dirmon in the web UI

Everything above can be done from [Rocket Job Mission Control](mission_control.html): create and edit
entries, set their `user_editable` job fields, enable, disable, and re-enable them, inspect failures,
and adjust the `DirmonJob` schedule and priority. Because Dirmon ships with Rocket Job, this UI is
available with no extra code, which is exactly what teams otherwise rebuild by hand for every project.

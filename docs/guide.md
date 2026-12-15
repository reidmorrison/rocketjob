---
layout: default
title: Programmer's Guide
mermaid: true
description: >-
  The full programming interface for simple jobs: writing them, the job lifecycle,
  fields, priorities, delayed processing, expiry, throttling and callbacks.
---

**Contents**

* TOC
{:toc}

This guide covers the full programming interface for writing and running simple Rocket Job jobs.
For jobs that process large files in parallel across many workers, see the
[Batch Guide](batch.html). For installation and configuration, see the
[Installation guide](installation.html).

## Writing Jobs

A job is a Ruby class that inherits from `RocketJob::Job` and implements, at a minimum, a `perform`
method. The work the job does goes inside `perform`.

Create the file `report_job.rb` in `app/jobs` in a Rails application, or in the `jobs` folder when
running standalone without Rails:

~~~ruby
class ReportJob < RocketJob::Job
  def perform
    puts "Hello World"
  end
end
~~~

Start, or re-start, Rocket Job servers to pick up the new code:

~~~bash
bundle exec rocketjob
~~~

Enqueue the job for processing:

~~~ruby
ReportJob.create!
~~~

The next available worker on any server picks up the job and runs `perform`. The job then completes,
or, when `perform` raises an exception, fails and keeps that exception. The value that `perform`
returns is not kept, see [Collecting Output](#collecting-output).

### Changing a job's code

In a Rails application that reloads its code when it changes, as it does in development
(`config.enable_reloading`, with the default `config.reload_classes_only_on_change`), a Rocket Job
server reloads it too, as `rails server` does, so it does not need a restart after each change: each
worker runs the new code from the next job that it reads. The server looks for changed files at most
once a second, for all of its workers, rather than before every job, so a job that a worker reads up
to a second after the server last finished looking, and reloading what changed, can still run the
code from before a change. Rails still looks before each job that Active Job runs. A reload waits
for the work that the workers are doing to finish, and they start no other work meanwhile. A simple
job runs to its end, and a worker works on the slices of a batch job until it next checks for other
jobs, every `re_check_seconds` (60 seconds by default). To see changes to a batch job sooner, lower
it in `config/environments/development.rb`:

~~~ruby
config.rocket_job.re_check_seconds = 5
~~~

Where Rails reloads the code before every request instead (`config.reload_classes_only_on_change =
false`), the workers do not check for changes: the server reloads the code only after each Active
Job job that it runs, which waits for the work of the other workers as above, so a changed Rocket
Job job keeps its old code until then, or until the server restarts.

Elsewhere, such as in production, restart the Rocket Job servers any time a job's source code
changes, so that the workers load the new code.

In a Rails application, a server loads the application as Rails does in production when it starts,
in every environment, before any worker reads a job: it runs the `before_eager_load` hooks, such as
those of `config.before_eager_load`, loads every class in the eager load paths of the application
and its engines, such as `app/jobs`, and those of gems with a Zeitwerk loader of their own, and has
each framework and engine in `config.eager_load_namespaces` load itself. Where `config.eager_load`
is false, such as in development, it can do so only once the application has initialized, so the
hooks run after its `after_initialize` blocks, rather than before them. After each reload it loads
the application's classes again, as Rails does where `config.eager_load` is true, without running
the hooks again. Keep job classes in an eager load path: one in a directory that is only in
`config.autoload_paths` keeps the code that it was first loaded with until the server restarts, as
does a job class that was deleted or renamed, for the jobs that are still queued. Until a file that
fails to load after a change is fixed, each worker that tries to load it logs the error and stops,
and the server starts others in their place, so that no job runs while its class is not loaded.

In development, a job should not wait for other jobs to finish, or for threads that it starts in
the Rails executor (`Rails.application.executor.wrap`), as with Sidekiq: a reload would wait for the
job, and they for the reload.

### Running a job in a console

When running Rails, start a console to try out a job directly, without starting a Rocket Job server:

~~~bash
bundle exec rails console
~~~

Define the job in the console:

~~~ruby
class HelloJob < RocketJob::Job
  def perform
    puts "Hello World"
  end
end
~~~

Run it inline in the current process:

~~~ruby
job = HelloJob.new
job.perform_now
# => Hello World
~~~

`perform_now` runs the job inline in the current process. It does not require the job to be saved
first, and it does not need a running Rocket Job server. Validations are still run before `perform`
is called. This approach is used heavily in tests so that a server is not needed to run them.

A job that was not saved stays in memory, also one that includes the [Cron](#scheduled-jobs)
plugin, which then does not schedule its next run, or the [ProcessingWindow](#processing-window)
plugin, which then runs it now, also outside its processing window. Use `create!` to schedule a job,
or to queue it for its processing window.

## The Job Lifecycle

Every job moves through a set of states, driven by a state machine. Knowing the states makes the
rest of this guide, and the [web interface](mission_control.html), easier to follow.

| State       | Meaning
|:------------|:------------
| `queued`    | Created and waiting for a worker. This is the initial state. A job whose `run_at` is in the future is `queued` and considered _scheduled_.
| `running`   | A worker is currently processing the job.
| `completed` | Finished successfully. This is an end state. By default the job is then destroyed (see [Retention](#retention)).
| `failed`    | Raised an exception. Retained so it can be retried or aborted.
| `paused`    | Temporarily halted, until resumed or aborted. Any job can be paused while `queued`; only [batch jobs](batch.html), and classes that set `self.pausable = true`, while `running`.
| `aborted`   | Cancelled and cannot be resumed. This is an end state.

The transitions between these states are `start`, `complete`, `fail`, `retry`, `pause`, `resume`,
`abort`, and `requeue`. Each transition has a matching pair of [callbacks](#callbacks), for example
`before_start` / `after_start`.

~~~mermaid
stateDiagram-v2
    [*] --> queued : create
    queued --> running : start
    running --> completed : complete
    completed --> [*]

    running --> failed : fail
    queued --> failed : fail
    paused --> failed : fail
    failed --> queued : retry

    queued --> paused : pause
    running --> paused : pause (pausable)
    paused --> running : resume (if paused while running)
    paused --> queued : resume (if paused while queued)

    running --> queued : requeue (worker died)

    queued --> aborted : abort
    running --> aborted : abort
    failed --> aborted : abort
    paused --> aborted : abort
    aborted --> [*]
~~~

Reading the diagram:

* A job is created `queued`, a worker picks it up with `start`, and on success it `complete`s. With
  the default `destroy_on_complete` the `completed` job is then destroyed.
* Any exception during processing triggers `fail`. A `failed` job is retained so it can be `retry`ed
  (back to `queued`) or `abort`ed.
* `pause` / `resume` temporarily halt a job. Any job can be paused while `queued`, but only
  [batch jobs](batch.html) (while they process their slices), and job classes that set
  `self.pausable = true`, can be paused while `running`. A job paused while `queued` resumes to
  `queued`, even one that ran before, such as a job retried after it failed, and one paused while
  `running` resumes to `running`.
* `requeue` returns a `running` job to `queued`. Rocket Job does this automatically when the server
  (worker) processing the job dies, so the job is retried elsewhere.
* `abort` cancels a job from almost any state. `completed` and `aborted` are the two end states.

Check the current state at any time:

~~~ruby
job.reload
job.state       # => :running
job.running?    # => true
job.completed?  # => false
~~~

### Triggering a transition

Each transition is callable as a method on the job, and every one comes in two forms:

* `job.abort` runs the transition **in memory**. The state field is updated on the instance, but the
  job is not saved until you call `job.save!` yourself.
* `job.abort!` (the bang form) runs the transition **and persists** the job in one step.

~~~ruby
# In memory: the database still shows the old state
job.abort
job.save!        # now the change is persisted

# Equivalent, in a single step
job.abort!
~~~

This applies to every transition, not just `abort`: `start`/`start!`, `complete`/`complete!`,
`fail`/`fail!`, `retry`/`retry!`, `pause`/`pause!`, `resume`/`resume!`, and `requeue`/`requeue!`. Use
the non-bang form when you want to make other changes to the job and save them together; use the bang
form for a one-shot transition. (Persistence is whiny: a failed save raises rather than returning
`false`.)

The [callbacks](#callbacks) of a transition run in both forms, and some of them write a saved job to
the database even in the non-bang form:

* `complete` destroys the job at once when `destroy_on_complete` is true, the default, so any later
  change to that instance, such as setting a field, raises `FrozenError`.
* With the [Retry](#automatic-retry) plugin, `fail` saves the job when it schedules a retry.
* The [Cron](#scheduled-jobs) plugin clears the job's `cron_schedule` in the database, and creates its
  next instance, when the job starts (or, with `cron_after_start = false`, when it completes, fails,
  or is aborted), and the [ProcessingWindow](#processing-window) plugin saves a job that starts
  outside its window back to `queued`.

`requeue` and `requeue!` take the name of a server, such as `job.requeue!("host:1234")`, and return a
`running` job to `queued` only when its worker is on that server. Without a server name they raise
`ArgumentError`.

## Fields

Every job already has a set of standard fields, and custom fields can be added with the `field`
keyword.

### Standard Fields

These fields exist on every job. The first group can be set when the job is created:

| Field                 | Type    | Default | Description
|:----------------------|:--------|:--------|:------------
| `description`         | String  |         | Human readable description, shown in the web interface.
| `priority`            | Integer | 50      | Business [priority](#business-priority) from 1 (highest) to 100 (lowest).
| `destroy_on_complete` | Boolean | true    | Destroy the job once it completes. See [Retention](#retention).
| `run_at`              | Time    |         | Do not run the job before this time. See [Delayed Processing](#delayed-processing).
| `expires_at`          | Time    |         | Discard the job if it has not started by this time. See [Expiry](#expiry).
| `log_level`           | Symbol  |         | Override the [log level](#logging) for this job. One of `:trace`, `:debug`, `:info`, `:warn`, `:error`, `:fatal`.

The remaining standard fields are read-only and maintained by Rocket Job itself:

| Field              | Type    | Description
|:-------------------|:--------|:------------
| `state`            | Symbol  | Current [state](#the-job-lifecycle). Do not modify directly.
| `created_at`       | Time    | When the job was created.
| `started_at`       | Time    | When processing started.
| `completed_at`     | Time    | When processing finished (also used for paused / aborted / failed times).
| `failure_count`    | Integer | Number of times the job has failed.
| `worker_name`      | String  | Name of the worker that started the job, while it is `running`. Cleared when the job completes, fails, pauses, or is aborted, retried or requeued, so a job resumed to `running` has none.
| `percent_complete` | Integer | Estimated progress from 0 to 100. A job can update this while running.
| `exception`        | Embedded | Details of the last exception, when the job has failed. See [Exception Handling](#exception-handling).

### User-Defined Fields

Add custom fields with the `field` keyword. A field has a name and a type:

~~~ruby
class ReportJob < RocketJob::Job
  # Retain the job when it completes so its fields can be inspected later
  self.destroy_on_complete = false

  # Custom field called `username` with a type of `String`
  field :username, type: String

  def perform
    logger.info "Username is #{username}"
    # Perform work here
  end
end
~~~

Set a field when the job is created:

~~~ruby
job = ReportJob.create!(username: "Jack Jones")
~~~

Retrieve the value:

~~~ruby
job.username
# => "Jack Jones"
~~~

Custom fields can also be read and set within the job itself. Set a field during `perform` to make
its value visible after the job completes:

~~~ruby
class ReportJob < RocketJob::Job
  self.destroy_on_complete = false

  field :username,   type: String
  field :user_count, type: Integer

  def perform
    # Read a supplied value
    puts username
    # Set a value so that it is visible after the job completes
    self.user_count = 123
  end
end
~~~

On completion the value can be viewed in [Mission Control](mission_control.html), or read
programmatically:

~~~ruby
job = ReportJob.completed.last
job.user_count
# => 123
~~~

### Field Types

Valid field types:

* Array
* Mongoid::Boolean
* Date
* DateTime
* Float
* Hash
* Integer
* BSON::ObjectId
* BSON::Binary
* Range
* Regexp
* String
* Mongoid::StringifiedSymbol
* Time
* TimeWithZone

**Note:** Ruby Symbols are deliberately not supported as a stored type. Use `String`, or
`Mongoid::StringifiedSymbol` when a value should behave like a symbol in Ruby but be stored as a
string.

**Note:** when using the `Hash` type, use only strings for key names, and avoid `.` (periods) in key
names: a query reads each period as a step into a nested Hash, so a value under such a key cannot be
found by a query:

~~~ruby
class ReportJob < RocketJob::Job
  self.destroy_on_complete = false

  field :statistics, type: Hash

  def perform
    # Saves, but cannot be queried: `where("statistics.this.is.bad" => 20)` does not find it
    self.statistics = {"this.is.bad" => 20}

    # Saves, but the symbol key is converted to a string. Not recommended:
    self.statistics = {valid: 39}

    # Saves correctly
    self.statistics = {"valid" => 39}
  end
end
~~~

### Field Defaults

A custom field can be given a default value:

~~~ruby
class ReportJob < RocketJob::Job
  self.destroy_on_complete = false

  field :username,   type: String,  default: "Joe Bloggs"
  field :user_count, type: Integer, default: 0

  def perform
    puts username
    self.user_count += 1
  end
end
~~~

~~~ruby
job = ReportJob.new
job.username
# => "Joe Bloggs"
~~~

Defaults can be procs, so they are calculated at runtime instead of class-load time:

~~~ruby
# Sets `report_date` by default to the date when the job is created:
field :report_date, type: Date, default: -> { Date.today }
~~~

When the default is a proc or lambda, it has access to the job itself:

~~~ruby
field :report_date,
      type:    Date,
      default: -> { new_record? ? Date.yesterday : Date.today }
~~~

Proc and lambda defaults are applied _after_ all other attributes are set. To apply the default
_before_ the other attributes are set, use `pre_processed: true`:

~~~ruby
field :report_date,
      type:          Date,
      default:       -> { new_record? ? Date.yesterday : Date.today },
      pre_processed: true
~~~

A plain default is evaluated once, at class-load time. A proc or lambda default is evaluated every
time a job is created, which is usually what is intended:

~~~ruby
field :report_date, type: Date, default: Date.today        # Evaluated once, when the class loads
field :report_date, type: Date, default: -> { Date.today } # Evaluated every time a job is created
~~~

### Field Settings

Fields support additional settings to control their behavior.

#### user_editable

By default, fields cannot be edited in [Mission Control](mission_control.html). To let web interface
users edit a field, both on the job and on a [DirmonEntry](dirmon.html), add `user_editable: true`:

~~~ruby
field :report_date, type: Date, user_editable: true
~~~

#### copy_on_restart

When a [scheduled job](#scheduled-jobs) creates its next instance, custom field values are not
carried across by default. Mark a field `copy_on_restart: true` to copy its value into the new
instance:

~~~ruby
field :report_date, type: Date, copy_on_restart: true
~~~

This is used by `RocketJob::Job#create_restart!`, which the [Cron](#scheduled-jobs) plugin relies on.

## Business Priority

Rocket Job runs jobs in business priority order. Priorities range from 1 to 100, where 1 is the
highest priority. Every job has a priority of 50 by default.

Priority based processing keeps workers fully utilized while ensuring business-critical work is
processed ahead of routine work.

Set the default priority for a job class:

~~~ruby
class ReportJob < RocketJob::Job
  self.priority = 70

  def perform
    # Perform work here
  end
end
~~~

Raise the priority for a single instance so that it jumps the queue:

~~~ruby
ReportJob.create!(priority: 5)
~~~

The priority can also be changed at runtime via [Mission Control](mission_control.html).

## Delayed Processing

Delay execution to a future time by setting `run_at`:

~~~ruby
ReportJob.create!(
  # Only run this job 2 hours from now
  run_at: 2.hours.from_now
)
~~~

A job whose `run_at` is in the future is _scheduled_: it stays `queued` until that time arrives, and
then runs as soon as a worker is available.

## Expiry

Sometimes a queued job is no longer relevant if processing has not started by a certain time. Set
`expires_at` and the job is discarded without processing if a worker has not picked it up by then:

~~~ruby
# Do not process this job if it is still queued 15 minutes from now
ReportJob.create!(expires_at: 15.minutes.from_now)
~~~

This is useful when workers are busy with higher priority jobs and the work would be stale by the
time it could run.

## Retention

By default, jobs are removed from the system automatically when they complete. To retain completed
jobs, set `destroy_on_complete` to false:

~~~ruby
class ReportJob < RocketJob::Job
  # Retain the job when it completes
  self.destroy_on_complete = false

  def perform
    # Perform work here
  end
end
~~~

Retained completed jobs are visible in [Mission Control](mission_control.html).

**Note:** a job that fails is always retained, regardless of `destroy_on_complete`. Use
`RocketJob::Jobs::HousekeepingJob` to clear out old failed jobs that are not being retried.

## Collecting Output

When a job runs, its result is usually a side effect: rows written to a database, emails sent, and
so on. Sometimes it is useful to keep a result on the job itself, to take further action or to
display to a user. Store it in a custom field:

~~~ruby
class ReportJob < RocketJob::Job
  # Retain the job after completion so the result can be read
  self.destroy_on_complete = false

  # Input field
  field :count, type: Integer

  # Output field
  field :result, type: Hash

  def perform
    self.result = {calculation: count * 1000}
  end
end
~~~

Queue the job:

~~~ruby
job = ReportJob.create!(count: 24)
~~~

Continue with other work, then read the result once the job has completed:

~~~ruby
if job.reload.completed?
  puts "Job result: #{job.result.inspect}"
end
~~~

## Job Status

A full status snapshot is available at any time:

~~~ruby
# Refresh the in-memory copy of the job
job.reload

# Current state, for example: :queued, :running, :completed
puts "Job is: #{job.state}"

# Complete status information, as displayed in Mission Control
puts "Full job status: #{job.status.inspect}"
~~~

`duration` returns how long the job has been running, or took to run:

~~~ruby
puts "The job has been running for: #{job.duration}"
~~~

## Scheduled Jobs

Scheduled jobs run on a regular schedule, like a crontab. They are a strong alternative to cron:
they are visible in [Mission Control](mission_control.html), they appear in the failed jobs list if
they fail and can be retried, and they can be run immediately with the `Run` button in the web
interface.

Add the `RocketJob::Plugins::Cron` plugin and set a `cron_schedule`. When a scheduled job is
created, it is queued to run at the next occurrence of the schedule. When that instance starts, a new
instance is automatically scheduled for the following occurrence, so a long run does not delay the
next one.

A run that takes longer than the interval therefore overlaps the next one: a job that takes 10
minutes but is scheduled every 5 minutes has two instances running at once. For runs that must not
overlap, set `self.cron_after_start = false`. The next instance is then created only once the current
one completes, fails, or is aborted, for the first occurrence after that, so the same job runs every
15 minutes. See [Scheduling options](#scheduling-options).

There is no centralized scheduler and no scheduler process to start. Any Rocket Job worker can run a
scheduled job, so there is no single point of failure. With a Linux cron, if the server hosting the
crontab is down when a task is due, that task is missed; Rocket Job has no such gap.

Create a scheduled job that runs at 1am UTC every day:

~~~ruby
class MyCronJob < RocketJob::Job
  include RocketJob::Plugins::Cron

  # Default cron schedule
  self.cron_schedule = "0 1 * * * UTC"

  def perform
    puts "DONE"
  end
end
~~~

Queue it using its default schedule:

~~~ruby
MyCronJob.create!
~~~

Once a scheduled job is queued it should not be created again. In Rails a common technique is a
migration that creates the scheduled job in each environment:

~~~ruby
class CreateMyCronJob < ActiveRecord::Migration[7.2]
  def up
    MyCronJob.create!
  end

  def down
    MyCronJob.delete_all
  end
end
~~~

### Ad-hoc and scheduled in one job

A single job can serve both as a scheduled job and as an on-demand job, by leaving the
`cron_schedule` unset by default and supplying it only when scheduling:

~~~ruby
class ReportJob < RocketJob::Job
  # No default cron_schedule, so the job can also be used for ad-hoc work
  include RocketJob::Plugins::Cron

  field :start_date, type: Date
  field :end_date,   type: Date

  def perform
    # Use `scheduled_at` to account for any delay in the job being picked up
    self.start_date ||= scheduled_at.beginning_of_week.to_date
    self.end_date   ||= scheduled_at.end_of_week.to_date

    puts "Running report, starting at #{start_date}, ending at #{end_date}"
  end
end
~~~

Create a scheduled instance by supplying a `cron_schedule`:

~~~ruby
ReportJob.create!(cron_schedule: "0 1 * * * America/New_York")
~~~

Create an ad-hoc instance by leaving the `cron_schedule` out:

~~~ruby
ReportJob.create!(start_date: 30.days.ago, end_date: 10.days.ago)
~~~

### The cron_schedule format

The `cron_schedule` field has the following format:

    *    *    *    *    *    *
    ┬    ┬    ┬    ┬    ┬    ┬
    │    │    │    │    │    │
    │    │    │    │    │    └ Optional: Timezone, for example: 'America/New_York', 'UTC'
    │    │    │    │    └───── day_of_week (0-7) (0 or 7 is Sun, or use 3-letter names)
    │    │    │    └────────── month (1-12, or use 3-letter names)
    │    │    └─────────────── day_of_month (1-31, L, -1..-31)
    │    └──────────────────── hour (0-23)
    └───────────────────────── minute (0-59)

* When specifying day of week, both day 0 and day 7 are Sunday.
* Ranges and lists of numbers are allowed.
* Ranges can include steps, so `1-9/2` is the same as `1,3,5,7,9`.
* Months and days of the week can be specified by name, using the first three letters (case does
  not matter).
* A `day_of_month` of `L` means the last day of the month.
* The timezone is recommended, to avoid issues with differing default timezones across servers and
  environments. For the complete list, see the
  [Wikipedia List of tz database time zones](https://en.wikipedia.org/wiki/List_of_tz_database_time_zones).

#### cron_schedule examples

| Description                                                                                   | cron_schedule
|:----------------------------------------------------------------------------------------------|:-------------
| Every minute                                                                                  |`* * * * *`
| Every 10 minutes                                                                              |`*/10 * * * *`
| Every 30 minutes on the half hour                                                             |`0,30 * * * *`
| Every hour on the hour                                                                        |`0 * * * *`
| Every day at 2am                                                                              |`0 2 * * *`
| 5am and 5pm daily                                                                             |`0 5,17 * * *`
| Every 4 hours                                                                                 |`0 */4 * * *`
| Every month                                                                                   |`0 0 1 * *`
| On the 5th and the 6th of every month                                                         |`0 0 5,6 * *`
| Last day of the month                                                                         |`0 12 L * *`
| 5 days before the end of the month                                                            |`0 0 -5 * *`
| Every day in January                                                                          |`0 0 * Jan *`
| Every day in January, May and August                                                          |`0 0 * Jan,May,Aug *`
| Quarterly                                                                                     |`0 0 1 */3 *`
| Annually                                                                                      |`0 0 1 1 *`
| Every Sunday and Friday at 5pm                                                                 |`0 17 * * Sun,Fri`
| First Monday of every month                                                                   |`0 12 * * Mon#1`
| Third Monday of every month                                                                   |`0 12 * * Mon#3`
| Last Sunday of every month                                                                    |`0 12 * * Sun#-1`
| Fri, Sat and Sun at 3:30pm                                                                     |`30 15 * * Fri,Sat,Sun`
| 4am and 5pm on Sunday and Monday only                                                          |`0 4,17 * * Sun,Mon`
| Every night from the 5th to the 12th                                                           |`30 0 5-12 * *`
| 10 days before the end of the month to 5 days before the end of the month                      |`0 0 -10--5 * *`
| Every second day, 10 days before the end of the month to 5 days before the end of the month    |`0 0 -10--5/2 * *`

To try out a cron entry and see when it would next run:

~~~ruby
Fugit::Cron.new("*/5 * * * *").next_time.to_utc_time
~~~

Or relative to a specific time:

~~~ruby
current_time = Time.parse("2018-01-01 10:00:00")
Fugit::Cron.new("*/5 * * * *").next_time(current_time).to_utc_time
~~~

### Running and changing a scheduled job

Make a scheduled job run immediately, rather than waiting for its next occurrence:

~~~ruby
MyCronJob.queued.first.run_now!
~~~

Change the schedule of an existing scheduled job:

~~~ruby
job               = MyCronJob.queued.first
job.cron_schedule = "0 1 * * * America/New_York"
job.save!
~~~

When the `cron_schedule` changes, the `run_at` is recalculated before saving, so the change takes
effect immediately.

### Scheduling options

The Cron plugin adds two further fields:

* `cron_singleton` (default `true`): prevent another instance of this job from being queued, running,
  failed, or paused with the _same_ `cron_schedule`. An instance with a different schedule string is
  still allowed. An instance clears its own `cron_schedule` once it has created its next instance,
  which by default is when it starts, so a running instance does not count, and this check does not
  stop runs from overlapping: see `cron_after_start`.
* `cron_after_start` (default `true`): when `true`, the next instance is scheduled as soon as the
  current one starts, so a long-running instance does not delay the next occurrence, but can overlap
  it. When `false`, the next instance is only scheduled once the current one completes, fails, or is
  aborted, so the next run does not start while this one runs, unless a failed run is retried: it
  then runs again while the next instance, scheduled when it failed, may run too.

### Carrying field values across runs

When a scheduled job creates its next instance, custom field values are not carried over by default:

~~~ruby
class MyCronJob < RocketJob::Job
  include RocketJob::Plugins::Cron

  self.cron_schedule = "0 0 * * * UTC"

  field :name, type: String

  def perform
    # Called every night at midnight UTC
  end
end
~~~

~~~ruby
MyCronJob.create!(name: "Joe Bloggs")
~~~

The first run uses `name`, but the next scheduled instance loses it. Mark the field
`copy_on_restart: true` to carry the value forward:

~~~ruby
class MyCronJob < RocketJob::Job
  include RocketJob::Plugins::Cron

  self.cron_schedule = "0 0 * * * UTC"

  # Retain the field value between scheduled instances
  field :name, type: String, copy_on_restart: true

  def perform
    # Called every night at midnight UTC
  end
end
~~~

### Notes

* When a scheduled job's time arrives, it runs only if a worker is available. If workers are busy
  with higher priority jobs, it runs once those finish, or once their priority is lowered.
* A scheduled job is not rescheduled if it has passed its `expires_at`. This lets a scheduled job
  destroy itself at a future date by setting `expires_at`.
* A scheduled job creates its next instance when it starts, or, with `cron_after_start = false`, when
  it completes, fails, or is aborted. At the same time it clears its own `cron_schedule`, so that
  retrying a failed instance does not create yet another schedule.
* If the next instance cannot be created, such as when it is not valid after a change to the job
  class, the job keeps its `cron_schedule`: by default it then fails as it starts, and retrying it,
  such as from Mission Control, schedules the next instance.

## Processing Window

A processing window ensures a job only runs between certain hours, regardless of when it was
created. This is useful for creating a job now that should only run later, during a specific window.
If the window is already open, the job can run immediately.

Examples:

* Process this job on Mondays between 8am and 10am.
* Run this job on the 1st of every month, from midnight, for the entire day.

Because the schedule supports timezones, it is easy to target UTC or any other zone.

~~~ruby
# Only run between 8:30am and 8:30pm Eastern. If it is after 8:30pm, schedule it
# to run at 8:30am the next day.
class BusinessHoursJob < RocketJob::Job
  include RocketJob::Plugins::ProcessingWindow

  # The start of the processing window
  self.processing_schedule = "30 8 * * * America/New_York"

  # How long the processing window stays open
  self.processing_duration = 12.hours

  def perform
    # Job will only run between 8:30am and 8:30pm Eastern
  end
end
~~~

A job created, or retried, outside its window gets a `run_at` of the start of the next window, so it
can run as soon as that window opens. A later `run_at`, such as one supplied when the job is
created, or the back-off of the [Retry](#automatic-retry) plugin, is kept: the job runs then if that
time is within a window, and otherwise at the start of the next window after it.

**Note:** if a job is created during the window but, due to busy or unavailable workers, is not
processed before the window closes, it is re-queued for the beginning of the next window.

## Automatic Retry

To have a job automatically retry itself on failure, without any manual intervention, add the
`RocketJob::Plugins::Retry` plugin:

~~~ruby
class ReportJob < RocketJob::Job
  include RocketJob::Plugins::Retry

  def perform
    # Perform work here
  end
end
~~~

### Retry attempts

The default number of attempts before giving up is 25, which spans about 20 days because of the
exponential back-off between retries: the delay before retry `n` is `(n - 1)**4 + 5` seconds.
Change the number of attempts with `retry_limit`:

~~~ruby
class ReportJob < RocketJob::Job
  include RocketJob::Plugins::Retry

  # Maximum number of times to retry before giving up
  self.retry_limit = 3

  def perform
    # Perform work here
  end
end
~~~

Override the limit per instance, or disable retries entirely for one instance with `retry_limit: 0`:

~~~ruby
ReportJob.create!(retry_limit: 10)
ReportJob.create!(retry_limit: 0)
~~~

### Notes

* Each retry is scheduled to run in the future using an exponential back-off, to avoid overwhelming
  a failed resource. While waiting to retry, the job appears as `queued` (or `running`), not
  `failed`, in [Mission Control](mission_control.html).
* A job is not retried if it has expired, if it exceeds its `retry_limit`, or if it fails
  validations when the retry is attempted (an error is logged, and the job stays `failed`, with its
  exception).
* While a job waits to be retried, its `exception` attribute keeps the exception that it failed with.
  Retrying a job by hand, such as from Mission Control, clears it, as for any job.

## Singleton

The Singleton plugin ensures that only one instance of a job class is `running`, `queued`, or
`paused` at a time. Saving a new instance fails validation while another is active:

~~~ruby
class ReportJob < RocketJob::Job
  include RocketJob::Plugins::Singleton

  def perform
    # Perform work here
  end
end
~~~

## Throttling

Throttles limit how much work of a given kind runs at once, so jobs cannot overwhelm shared
resources.

Whenever a throttle holds a job back, the reason is recorded on the job in the `throttled_by` field
(with `throttled_at`) and shown in Mission Control, so it is clear why a job is sitting in `queued`
rather than running. The reason is cleared automatically once the job is allowed to start.

### Throttle Running Jobs

Because it is common to run hundreds or thousands of workers, an unbounded job class could mount a
distributed denial of service against a shared resource. Limit how many instances of a job class run
at the same time with `throttle_running_jobs`:

~~~ruby
class MyJob < RocketJob::Job
  # Maximum number of jobs of this class to run at the same time
  self.throttle_running_jobs = 25

  def perform
    # ...
  end
end
~~~

Jobs in excess of the limit stay `queued` and only start once the running count drops below
`throttle_running_jobs`.

To throttle across several job classes together, set a shared `throttle_group` on each; the limit
then applies to the combined group rather than per class.

**Notes:**

* The number of running jobs will not exceed the limit.
* A job may briefly appear to run over the limit and then immediately return to `queued`. This is
  expected: a worker claims the job and only then verifies the throttle, which prevents another
  worker from grabbing the same job and exceeding the limit.

### Throttle Dependent Jobs

Prevent a job from running while instances of other job classes are running. This job stays queued
while any `FirstJob` or `SecondJob` is running:

~~~ruby
class MyJob < RocketJob::Job
  include RocketJob::Plugins::ThrottleDependentJobs

  self.dependent_jobs = ["FirstJob", "SecondJob"]

  def perform
    # ...
  end
end
~~~

The dependent job classes can also be declared with `depends_on_job`:

~~~ruby
class MyJob < RocketJob::Job
  include RocketJob::Plugins::ThrottleDependentJobs

  depends_on_job FirstJob, SecondJob

  def perform
    # ...
  end
end
~~~

### Custom Throttles

Define custom throttles with `define_throttle`. The named method returns true when the throttle is
exceeded, in which case the job is left queued and re-checked later (every
`RocketJob::Config.re_check_seconds`, which defaults to 60 seconds):

~~~ruby
class MyJob < RocketJob::Job
  # Do not run this job when the MySQL replica delay exceeds 5 minutes
  define_throttle :mysql_throttle_exceeded?

  def perform
    # ...
  end

  private

  # Returns true if the MySQL replica delay exceeds 5 minutes
  def mysql_throttle_exceeded?
    status        = ActiveRecord::Base.connection.select_one("show slave status")
    seconds_delay = Hash(status)["Seconds_Behind_Master"].to_i
    seconds_delay >= 300
  end
end
~~~

Pass a `description:` to control the reason shown in Mission Control when this throttle holds the job
back. It can be a String, or a Proc that receives the job and returns a String so the reason can
include runtime detail:

~~~ruby
define_throttle :mysql_throttle_exceeded?,
                description: "Throttled: MySQL replica delay exceeds 5 minutes"
~~~

When no `description:` is given, a humanized form of the method name is used. The same `description:`
option is available on `define_batch_throttle` for batch jobs.

Pass a `filter:` to choose which jobs the worker that found the throttle exceeded leaves out until it
checks again. By default it leaves out every job of the class (`:throttle_filter_class`), while
`:throttle_filter_id` leaves out only this job. A `filter:` can also name a method of the job, or be a
Proc that receives the job, that returns a Hash of MongoDB criteria that the worker adds to the query
that it finds jobs with, so that it only works on jobs that match them, such as
`{:_type.nin => [self.class.name]}`, which leaves out every job of the class. A filter that returns
`nil` or `false` throttles nothing: the job runs, as though the throttle was not exceeded, and the
throttles defined after it are not checked.

~~~ruby
define_throttle :mysql_throttle_exceeded?,
                filter: :throttle_filter_id
~~~

## Transactions

The `RocketJob::Plugins::Transaction` plugin wraps every `perform` call in an Active Record
transaction. If `perform` raises an exception, any database changes are rolled back. For
[batch jobs](batch.html), the transaction wraps each slice, so an entire slice either succeeds or is
rolled back, whether the job includes the plugin before or after `RocketJob::Batch`.

A slice whose transaction rolled back, because one of its records raised, or a slice callback that
runs within the transaction, or its commit, failed, is processed again from its first record when it
is retried, and the results of that attempt replace the output that the failed attempt stored. So is
a slice whose `around_slice` callback within the transaction rescued the exception of a record, which
leaves the slice done, once something else within the transaction fails, since it rolls back what the
records changed. An `around_slice` callback outside the transaction that rescues the exception that
rolled it back leaves the slice done, without what its records changed, so a failure after that
processes none of its records again. With
[`RocketJob::Batch::Statistics`](batch.html#gathering-statistics), the counts of an attempt that
rolled back are not kept, so each record is counted once. A slice that fails after its transaction
committed, such as in an `after_slice` callback that was registered before the job included the
plugin, and so runs outside the transaction, processes none of its records again, as in any batch
job.

A slice whose records are not processed, because a slice callback halted the slice callbacks, such as
with `throw(:abort)`, or a `before_slice` callback stopped the job, such as with `pause!`, rolls back
what the callbacks within its transaction changed, since they run again when the slice is processed.

`ActiveRecord::Rollback` is the exception that Active Record rescues to roll a transaction back
without an error. Raised in `perform`, it rolls back what the job, or the whole slice, changed, and
the job completes as though `perform` had returned. In a batch job the slice is then done, so its
records after the one that raised it are never processed, also when the slice then fails, such as in
an `after_slice` callback that runs outside the transaction: its retry processes none of its records
again. Raise another exception to fail the job, or the slice, instead.

~~~ruby
# Update a User and create an Audit entry as a single database transaction.
# If Audit.create! fails, the user change is also rolled back.
class MyJob < RocketJob::Job
  include RocketJob::Plugins::Transaction

  def perform
    u = User.find_by(name: "Jack")
    u.age = 21
    u.save!

    Audit.create!(table: "user", description: "Changed age to 21")
  end
end
~~~

**Performance:**

* On CRuby an empty transaction block takes about 1ms.
* On JRuby an empty transaction block takes about 55ms.

**Note:** this plugin is only activated if Active Record has already been loaded.

## Persistence

The persistence methods follow the conventions used by other ActiveRecord-like frameworks.

### Job.create!

Enqueue a single job for processing. Raises an exception on a validation error.

~~~ruby
ReportJob.create!(report_date: Date.yesterday)
~~~

### Job#save!

Enqueue a new job, or save changes to an existing one, atomically. Raises an exception on a
validation error.

~~~ruby
job             = ReportJob.new
job.report_date = Date.yesterday
job.save!
~~~

### Job#update_attributes!

Update the supplied attributes, along with any other dirty fields. Raises an exception on a
validation error.

~~~ruby
job.update_attributes!(report_date: Date.yesterday)
~~~

### Job#update_attribute

Update a single attribute, bypassing validations.

~~~ruby
job.update_attribute(:report_date, Date.yesterday)
~~~

### Job#delete

Delete the job from the database _without_ running callbacks.

~~~ruby
job.delete
~~~

### Job#destroy

Delete the job from the database, running callbacks.

~~~ruby
job.destroy
~~~

### Job.delete_all

Delete jobs from the database _without_ running callbacks. Scope it to a job class, or call it on
`RocketJob::Job` for all jobs.

~~~ruby
ReportJob.delete_all
RocketJob::Job.delete_all
~~~

### Job.destroy_all

Delete jobs from the database, running callbacks. Scope it to a job class, or call it on
`RocketJob::Job` for all jobs.

~~~ruby
ReportJob.destroy_all
RocketJob::Job.destroy_all
~~~

## Queries

Beyond [Mission Control](mission_control.html), it is often useful to access jobs programmatically
while they run. Because each job is a single MongoDB document, everything about a job is available
through ordinary queries.

Find the most recently submitted job:

~~~ruby
job = RocketJob::Job.last
~~~

Find a specific job by id:

~~~ruby
job = RocketJob::Job.find("55aeaf03a26ec0c1bd00008d")
~~~

Change its priority:

~~~ruby
job          = RocketJob::Job.find("55aeaf03a26ec0c1bd00008d")
job.priority = 32
job.save!
~~~

Or update an attribute directly, skipping the separate save:

~~~ruby
job = RocketJob::Job.find("55aeaf03a26ec0c1bd00008d")
job.update_attributes(priority: 32)
~~~

How long has the last job been running?

~~~ruby
job = RocketJob::Job.last
puts "The job has been running for: #{job.duration}"
~~~

How many `MyJob` jobs are currently being processed?

~~~ruby
count = MyJob.running.count
~~~

Retry all failed jobs in the system:

~~~ruby
RocketJob::Job.failed.each(&:retry!)
~~~

Is a particular job still running?

~~~ruby
job = RocketJob::Job.find("55aeaf03a26ec0c1bd00008d")

if job.completed?
  puts "Finished!"
elsif job.running?
  puts "The job is being processed by worker: #{job.worker_name}"
end
~~~

The state scopes (`queued`, `running`, `completed`, `failed`, `paused`, `aborted`) and the
`scheduled` and `queued_now` scopes are all available. For full query syntax, see the
[Mongoid Queries documentation](https://www.mongodb.com/docs/mongoid/current/reference/queries/).

### Querying custom fields

Custom fields can be used in queries to find a specific instance of a job class:

~~~ruby
class ReportJob < RocketJob::Job
  self.destroy_on_complete = false

  field :report_date, type: Date, default: -> { Date.today }

  def perform
    puts report_date
  end
end
~~~

~~~ruby
job = ReportJob.where(report_date: Date.yesterday).first
~~~

## Callbacks

Callbacks let custom behavior run at many points in the job lifecycle.

Perform callbacks:

* `before_perform`
* `after_perform`
* `around_perform`

Persistence callbacks:

* `after_initialize`
* `before_validation`
* `after_validation`
* `before_save`
* `before_create`
* `after_create`
* `after_save`

Lifecycle (state transition) callbacks, one pair per [state transition](#the-job-lifecycle):

* `before_start` / `after_start`
* `before_complete` / `after_complete`
* `before_fail` / `after_fail`
* `before_retry` / `after_retry`
* `before_pause` / `after_pause`
* `before_resume` / `after_resume`
* `before_abort` / `after_abort`
* `before_requeue` / `after_requeue`

Send an email when a job starts, completes, fails, or aborts, with an
[Action Mailer](https://guides.rubyonrails.org/action_mailer_basics.html) mailer:

~~~ruby
class JobMailer < ActionMailer::Base
  default from: "jobs@example.com"

  def started(recipients, job)
    mail(to: recipients, subject: "#{job.class.name} started", body: "Job #{job.id} started.")
  end

  def completed(recipients, job)
    mail(to: recipients, subject: "#{job.class.name} completed", body: "Job #{job.id} completed.")
  end

  def failed(recipients, job)
    mail(to: recipients, subject: "#{job.class.name} failed", body: job.exception.message)
  end

  def aborted(recipients, job)
    mail(to: recipients, subject: "#{job.class.name} aborted", body: "Job #{job.id} was aborted.")
  end
end
~~~

The job calls the mailer from its callbacks:

~~~ruby
class MyJob < RocketJob::Job
  field :email_recipients, type: Array

  after_start    :email_started
  after_complete :email_completed
  after_fail     :email_failed
  after_abort    :email_aborted

  def perform
    # ...
  end

  private

  def email_started
    JobMailer.started(email_recipients, self).deliver_now
  end

  def email_completed
    JobMailer.completed(email_recipients, self).deliver_now
  end

  def email_failed
    JobMailer.failed(email_recipients, self).deliver_now
  end

  def email_aborted
    JobMailer.aborted(email_recipients, self).deliver_now
  end
end
~~~

Callbacks can be used to insert "middleware" into a single job class, or into all jobs. For example,
an `after_fail` callback can implement a custom retry policy, such as retrying immediately up to
three times.

Before callbacks run in the order they are defined. After callbacks run in the _reverse_ order to
which they were defined:

~~~
before_1
before_2
perform
after_2
after_1
~~~

A full example, including around callbacks:

~~~ruby
class MyJob < RocketJob::Job
  before_perform do
    puts "BEFORE 1"
  end

  around_perform do |job, block|
    puts "AROUND 1 BEFORE"
    block.call
    puts "AROUND 1 AFTER"
  end

  before_perform do
    puts "BEFORE 2"
  end

  after_perform do
    puts "AFTER 1"
  end

  around_perform do |job, block|
    puts "AROUND 2 BEFORE"
    block.call
    puts "AROUND 2 AFTER"
  end

  after_perform do
    puts "AFTER 2"
  end

  def perform
    puts "PERFORM"
    23
  end
end
~~~

Run it inline, without workers:

~~~ruby
MyJob.new.perform_now
~~~

Output:

~~~
BEFORE 1
AROUND 1 BEFORE
BEFORE 2
AROUND 2 BEFORE
PERFORM
AFTER 2
AROUND 2 AFTER
AFTER 1
AROUND 1 AFTER
~~~

For more on callbacks, see the
[Mongoid Callbacks documentation](https://www.mongodb.com/docs/mongoid/current/reference/callbacks/).

## Validations

The usual [Active Model validations](https://guides.rubyonrails.org/active_record_validations.html)
are available, since jobs expose Active Model:

~~~ruby
class ReportJob < RocketJob::Job
  field :login, type: String
  field :count, type: Integer

  validates_presence_of :login
  validates :count, inclusion: 1..100
end
~~~

Validations run before a job is saved and before `perform_now` runs the job inline, so a malformed
job is rejected up front rather than mid-run.

## Exception Handling

When a job fails, the exception and its full backtrace are stored on the job to aid problem
determination:

~~~ruby
if job.reload.failed?
  puts "Job failed with: #{job.exception.class_name}: #{job.exception.message}"
  puts "Backtrace:"
  puts job.exception.backtrace.join("\n")
end
~~~

## Thread Safety

Each Rocket Job server process runs a pool of worker threads, one job per thread, all in the same
process. Many jobs therefore run `perform` concurrently, so a job's `perform` method must be
thread-safe. See [Architecture and Internals](architecture.html) for why Rocket Job uses threads.

Each job runs on its own instance, so ordinary instance state inside `perform` (the job's own
fields and instance variables) is safe. What is not safe is shared mutable state:

* Do not write to global variables or mutable class-level state from `perform`. Two threads can
  touch them at once.
* Make any shared cache thread-safe. A lazy `@@cache ||= ...` on shared class state can race;
  initialize it at load time, or use a thread-safe structure such as `Concurrent::Map` from
  `concurrent-ruby`, which Rocket Job already depends on.
* Any third party client called inside `perform` must itself be thread-safe, or be created per call.

~~~ruby
class ReportJob < RocketJob::Job
  field :report_date, type: Date, default: -> { Date.today }
  field :row_count,   type: Integer

  def perform
    # Safe: local and instance state, scoped to this job instance / thread
    rows = Report.rows_for(report_date)
    self.row_count = rows.size
  end
end
~~~

## Extending Jobs with Plugins

`RocketJob::Job` is composed from plugin modules (see
[the composition model](architecture.html#the-job-is-a-composition-of-plugins)). Custom behavior can be
packaged the same way, as an `ActiveSupport::Concern` that adds fields, callbacks, validations, and
methods to any job that includes it.

For example, a reusable plugin that emails a list of recipients whenever a job fails:

~~~ruby
require "active_support/concern"

module EmailOnFailure
  extend ActiveSupport::Concern

  included do
    # Add a persisted, user-editable field to every job that includes this plugin
    field :email_recipients, type: Array, default: [], user_editable: true

    # Hook into the job lifecycle
    after_fail :email_failure
  end

  private

  def email_failure
    return if email_recipients.empty?

    JobMailer.failed(email_recipients, self).deliver_now
  end
end
~~~

Include it in any job:

~~~ruby
class ReportJob < RocketJob::Job
  include EmailOnFailure

  def perform
    # ...
  end
end
~~~

~~~ruby
ReportJob.create!(email_recipients: ["ops@example.com"])
~~~

A plugin for batch jobs puts its batch setup, such as a batch throttle or a slice callback, in a
`rocket_job_batch_plugin` block. The block runs in the job class once it includes `RocketJob::Batch`, so
the plugin works whether a job includes it before or after `RocketJob::Batch`:

~~~ruby
module ReplicaDelayThrottle
  extend ActiveSupport::Concern

  included do
    rocket_job_batch_plugin do
      define_batch_throttle :replica_delay_exceeded?
    end
  end

  private

  # Do not process any slices while the replica is more than 5 minutes behind.
  def replica_delay_exceeded?
    ReplicaStatus.seconds_behind >= 300
  end
end
~~~

Before writing a plugin, check whether a built-in one already covers the need. Rocket Job ships
optional plugins under `RocketJob::Plugins` ([Cron](#scheduled-jobs), [Singleton](#singleton),
[Retry](#automatic-retry), [ProcessingWindow](#processing-window),
[ThrottleDependentJobs](#throttle-dependent-jobs), [Transaction](#transactions)) and batch plugins
under `RocketJob::Batch`. For example, include `RocketJob::Plugins::Singleton` rather than
hand-rolling a singleton validation.

## Logging

Every job has a `logger`, provided by [Semantic Logger](https://logger.reidmorrison.com), which names
each entry after the job's class. Each entry written while the job runs, by any logger, is tagged with
the job's class as `job_class` and its id as `job_id`, so that every entry of one run of a job can be
found by its id, and those of every job of a class by its class:

~~~ruby
class ReportJob < RocketJob::Job
  def perform
    logger.info "Starting report"
    logger.measure_info("Built report") do
      # ... work whose duration is logged ...
    end
  end
end
~~~

Rocket Job automatically logs the start and completion of every `perform`, including its duration.
How long each job takes is recorded as a metric too, whatever is logged, see [Metrics](#metrics).

The `log_level` field overrides the log level for a single job, which is useful for quietening a
noisy job or, conversely, turning up logging to `:trace` to debug one job. It applies to what is
logged while `perform` runs; the "Start #perform" and "Completed #perform" entries that Rocket Job
logs around it are still logged at `:info`:

~~~ruby
# Only log warnings and above from the perform of this job instance
ReportJob.create!(log_level: :warn)
~~~

For full logging configuration, see the [Semantic Logger documentation](https://logger.reidmorrison.com).

## Metrics

Rocket Job records metrics about the jobs it runs through
[Semantic Logger](https://logger.reidmorrison.com/metrics.html), named as the
[OpenTelemetry semantic conventions](https://opentelemetry.io/docs/specs/semconv/messaging/) name
them, and otherwise under `rocket_job`, as Rails Semantic Logger names those of Sidekiq and Solid
Queue. They cost almost nothing until the application adds a metric appender, such as one that sends
them to an OpenTelemetry collector:

~~~ruby
SemanticLogger.add_appender(metric: :otlp)
~~~

In a Rails application, declare it with the other appenders of
[Rails Semantic Logger](https://logger.reidmorrison.com/rails.html).

Every metric is recorded through the logger named `RocketJob`, its instrumentation scope, with the
dimension `messaging.system.name` (`rocket_job`), and each metric about a job with
`rocket_job.job.class`, the class of the job, or for an Active Job that Rocket Job runs, the class of
the Active Job, such as `WelcomeEmailJob`:

| Metric | Kind | What it records |
| --- | --- | --- |
| `messaging.process.duration` | histogram, `s` | How long the run of a simple job took, its `perform` and the callbacks around it, with `error.type` when it raised. Rails Semantic Logger also records the run of an Active Job that Rocket Job runs, with `messaging.system.name` `active_job` |
| `messaging.client.sent.messages` | counter, `{message}` | The jobs created |
| `rocket_job.queue.duration` | histogram, `s` | How long a job waited for a worker, from when it became ready to run (when it was created, or its `run_at` if later) until a worker started it, so not for a job run with `perform_now`. A job whose `run_at` was cleared before it came, such as with `run_now!`, waits from when it was created. A retry that the Retry plugin scheduled waits from its `run_at`, except for a batch job whose slices failed, which goes back to running without a worker starting it, and records nothing; a job retried by hand records nothing, except a batch job whose `before_batch` callbacks failed, which starts afresh |
| `rocket_job.job.duration` | histogram, `s` | How long a job ran, from when it started until it completed, failed or was aborted while running or paused: for a batch job, across every worker that worked on it, pauses included, and from when it first started for one that failed and was retried. A failed job adds the class name that its exception records as `error.type` (`RocketJob::JobException` for a batch job whose slices failed), and an aborted job adds `aborted` |
| `rocket_job.slice.duration` | histogram, `s` | How long a worker took to process one slice of a batch job, with `error.type` when it failed |
| `rocket_job.slice.records` | counter, `{record}` | The records of batch jobs that were processed, also those of a slice processed before one of its records failed |
| `rocket_job.batch.callback.duration` | histogram, `s` | How long the `before_batch` or `after_batch` callbacks took, by `rocket_job.batch.callback.name` |
| `rocket_job.throttles` | counter, `{throttle}` | Each time that a throttle held back a job or a slice, by `rocket_job.throttle.name`, such as `throttle_running_jobs` |

Each server also reports its workers once in each interval, as the up-down counter
`rocket_job.worker.count`, by `rocket_job.worker.state`: `busy` while a worker works on a job, and
`idle` while it waits for one.

With `RocketJob::Config.report_job_counts = true` (`config.rocket_job.report_job_counts` in Rails),
each server also reports, once in each interval, the gauges `rocket_job.job.count`, the jobs of each
class in each state (`rocket_job.job.state`, where `scheduled` is a job queued to run later),
`rocket_job.queue.latency`, how long the job of each class that has been ready to run the longest has
waited, and `rocket_job.slice.count`, the slices that the running batch jobs have left, by
`rocket_job.slice.state`. It is off by default, since every server reads them from MongoDB once in
each interval. Every server reads the same jobs, so take the highest reading of a gauge across the
servers, never their sum.

A server reads these gauges on threads of their own, so that a slow read, such as over a large jobs
collection, never holds up the export of its other metrics. Each interval reports the counts read at
the previous one, so they are at least one interval old, and none are reported until the first read
finishes. A read that fails leaves the gauges out until a read succeeds, and so does a read still
under way at the next interval, such as one that takes longer than the interval, until it finishes.
The first of a run of failed reads is logged, and the first skipped read, but not the rest.

### Dashboard

In development, a Rails application can show these metrics on a Rocket Job dashboard in the local
OpenTelemetry Collector, ClickHouse and Grafana stack of
[Rails Semantic Logger](https://logger.reidmorrison.com/rails-observability.html):

~~~bash
bin/rails generate rails_semantic_logger:observability
bin/rails generate rocket_job:observability
~~~

The first writes the stack, and sends the application's logs and metrics to it in development. The
second writes `observability/grafana/dashboards/rocket_job.json`, which Grafana loads beside the
Rails dashboards when it starts. It charts each metric above by job class, and each job class links to
its log entries on the stack's Logs dashboard. Its Queue charts, and the slices left by the running
batch jobs, need `config.rocket_job.report_job_counts = true`.

To see it without an application of your own, the
[demo](https://github.com/reidmorrison/rocketjob/tree/main/demo) runs Rocket Job servers with sample
jobs in Docker, sending their logs and metrics to the stack.

## Writing Tests

### In-memory jobs

Jobs can be created and run entirely in memory, without being persisted. This is useful for tests,
for trying out jobs in a console, and even, in production, for running a diagnostic job in a console
without active workers picking it up.

~~~ruby
class ReportJob < RocketJob::Job
  # Retain the job on completion
  self.destroy_on_complete = false

  def perform
    puts "Hello World"
    45
  end
end
~~~

Create an in-memory instance with `.new` instead of `.create!`:

~~~ruby
job = ReportJob.new
~~~

Run the whole job in memory with `#perform_now`. For a simple job, it returns the value that
`perform` returned:

~~~ruby
job.perform_now
# => 45
~~~

The job should complete successfully:

~~~ruby
job.completed?
# => true
~~~

If it failed in memory, inspect its attributes:

~~~ruby
p(job.attributes) if job.failed?
~~~

### Minitest example

A Minitest test for the `ReportJob` above:

~~~ruby
require_relative "test_helper"

class ReportJobTest < Minitest::Test
  describe ReportJob do
    # Create an in-memory instance of the ReportJob
    let(:report_job) { ReportJob.new }

    describe "#perform_now" do
      it "returns 45" do
        # A new job is immediately in queued state
        assert report_job.queued?

        # perform_now returns the value that perform returned
        assert_equal 45, report_job.perform_now

        # The job should complete successfully
        assert report_job.completed?, -> { report_job.attributes }
      end
    end
  end
end
~~~

## Command Line Interface

Rocket Job ships with the `rocketjob` command for starting and managing servers.

### Starting a server

Start a server with the default of 10 workers:

~~~bash
bundle exec rocketjob
~~~

Start a server with 2 workers:

~~~bash
bundle exec rocketjob --workers 2
~~~

### Limiting which jobs a server runs

A server can be restricted to a subset of job classes, or to jobs matching a query. This is useful
for dedicating servers to particular workloads.

Run only `DirmonJob` and `WeeklyReportJob` (the filter is a case-insensitive regular expression):

~~~bash
bundle exec rocketjob --include "DirmonJob|WeeklyReportJob"
~~~

Run everything _except_ those classes:

~~~bash
bundle exec rocketjob --exclude "DirmonJob|WeeklyReportJob"
~~~

Restrict to jobs matching a MongoDB query, supplied as JSON. For example, only high priority jobs:

~~~bash
bundle exec rocketjob --where '{"priority":{"$lte":25}}'
~~~

**Note:** regular expressions and JSON must be quoted and escaped appropriately for the shell.

A blank filter, such as `--exclude "$EXCLUDE"` with the variable unset, is ignored, as if it was not
given.

### Server options

| Option                          | Description
|:--------------------------------|:------------
| `-n`, `--name NAME`             | Unique name of this server. Default: `host_name:PID`.
| `-w`, `--workers COUNT`         | Number of worker threads to start.
| `--include REGEXP`              | Only run job classes matching this case-insensitive regular expression.
| `-E`, `--exclude REGEXP`        | Do not run job classes matching this case-insensitive regular expression.
| `-W`, `--where JSON`            | Only run jobs matching this MongoDB query filter, as a JSON string.
| `-q`, `--quiet`                 | Write only to the log file, not stdout. Needed when running as a daemon.
| `-d`, `--dir DIR`               | Directory of the Rails app, if not the current directory.
| `-e`, `--environment ENV`       | Environment to run in. Default: `RAILS_ENV` or `RACK_ENV` or `development`.
| `-l`, `--log_level LEVEL`       | Log level: `trace`, `debug`, `info`, `warn`, `error`, or `fatal`.
| `-f`, `--log_file FILE`         | Standalone only: log file to write to. Default: `log/<environment>.log`.
| `--pidfile PATH`                | Write a pidfile to PATH.
| `-m`, `--mongo FILE`            | Mongoid config file, read when Mongoid has no configuration. Default: `config/mongoid.yml`.
| `-s`, `--symmetric-encryption FILE` | Symmetric Encryption config file, read with the Mongoid config file. Default: `config/symmetric-encryption.yml`.
| `-v`, `--version`               | Print the Rocket Job version.
| `-h`, `--help`                  | Print these options.

The option marked "Standalone only" applies to a server that runs without Rails: in a Rails
application, Rails Semantic Logger chooses the log file. Mongoid and Symmetric Encryption load
their own configuration files in a Rails application too, so a server reads the files of `-m` and
`-s` without Rails, or when Rails configured no Mongoid client. In a Rails application, an option
given on the command line, such as `--name` or `--workers`, takes the place of the same setting in
`config.rocket_job`.

Each server needs a name of its own. A server does not start while another server of the same name
is running: it exits with an error that names that server. A server of the same name that has missed
its last 4 heartbeats, 60 seconds by default, such as one that was killed, or that has not finished
starting that long after it was created, is replaced, which requeues its jobs, see
[Deploy with Docker](deployment.html#deploy-with-docker).

### Managing running servers

These commands send an event to running servers, coordinated through MongoDB. Each takes an optional
complete or partial server name; with no name, the action applies to all servers.

| Option                    | Description
|:--------------------------|:------------
| `--list [FILTER]`         | List active servers, optionally filtered by name.
| `--refresh [SECONDS]`     | When listing, refresh every SECONDS (default 1 second).
| `--stop [SERVER_NAME]`    | Stop server(s) once their in-process workers have finished.
| `--kill [SERVER_NAME]`    | Hard kill server(s).
| `--pause [SERVER_NAME]`   | Pause server(s).
| `--resume [SERVER_NAME]`  | Resume paused server(s).
| `--dump [SERVER_NAME]`    | Have server(s) write a worker thread dump to their log file.

## Next steps

* [Batch Guide](batch.html): process large files in parallel across many workers.
* [Dirmon](dirmon.html): trigger jobs automatically when files arrive.
* [Mission Control](mission_control.html): the web interface.
* [Installation](installation.html): Rails, standalone, and the web interface.

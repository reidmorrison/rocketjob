# Rocket Job demo

Rocket Job servers running sample jobs in a Rails app, sending their logs and metrics to an OpenTelemetry
Collector, ClickHouse and Grafana, with the Rocket Job dashboard beside those of
[Rails Semantic Logger](https://logger.reidmorrison.com/rails-observability.html). It needs Docker, and the
`rails_semantic_logger` checkout beside this one, whose observability stack it runs.

```sh
docker compose -f demo/compose.yml up --build -d
open http://localhost:3401     # Grafana: the Rocket Job dashboard, then Jobs, Overview, Logs, Metrics and Semantic Logger
```

The `traffic` service creates a steady mix of jobs. For a burst, more than the workers keep up with for a
while, so that the queue grows and drains:

```sh
docker compose -f demo/compose.yml run --rm traffic bin/rails demo:burst
```

The servers' version is the minute they started. Restart them to release a new version, which every
dashboard marks with a purple line (a restart within the same minute keeps the version):

```sh
docker compose -f demo/compose.yml restart rocketjob
```

ClickHouse answers SQL at http://localhost:8124/play (user `dev`, password `dev`). Stop the demo, and
delete its data, with `docker compose -f demo/compose.yml down --volumes`.

The ports are not those of the Rails Semantic Logger demo, so both can run at once: Grafana on 3401
(`GRAFANA_PORT`), ClickHouse on 8124 (`CLICKHOUSE_PORT`) and the Collector on 4319 (`OTLP_PORT`).
To use a checkout elsewhere, set `RAILS_SEMANTIC_LOGGER_PATH` to its absolute path.

## How it is built

Nothing here is a maintained Rails app. `Dockerfile` runs `rails new` with `template.rb`, which adds
Rocket Job from this checkout, and Rails Semantic Logger from rubygems.org, runs
`rails generate rails_semantic_logger:observability` and `rails generate rocket_job:observability` as a
user would, then adds the demo's jobs and traffic tasks from `files/`. `compose.yml` includes the
generator's own `compose.observability.yml` from the `rails_semantic_logger` checkout, merged with
`compose.observability.override.yml`, so the demo runs the stack and Collector config that the generator
writes, with the dashboards that both generators wrote into the app. Keep that checkout at the version of
the gem, so that the stack and the dashboards agree. Two `rocketjob` servers each run 5 workers, against
MongoDB in the `mongodb` service.

The template turns on `config.rocket_job.report_job_counts`, for the jobs in each state, the oldest queued
job and the slices left, and logs at info, since the MongoDB driver logs each command at debug.

| Job | Shape |
| --- | --- |
| `InvoiceJob` | Many small, quick jobs, at a higher priority than the others |
| `ReportJob` | One attempt in eight raises, and the Retry plugin retries it; every twentieth report fails each retry, and stays failed. Some are scheduled to run up to 90 seconds later |
| `ExportJob` | `throttle_running_jobs 1`: only one runs at once, and the workers that find the others count the throttle |
| `ImportJob` | A batch job of 2,000 to 8,000 rows, in slices of 100, at most 6 workers at once, with `before_batch` and `after_batch` callbacks. One import in four has a bad row, which fails its slice, and so the job |
| `RollupJob` | A cron job every minute, held back while an import runs (`ThrottleDependentJobs`) |
| `HousekeepingJob` | Rocket Job's own, every minute, removing the jobs that completed, failed or were aborted more than 5 minutes ago |

Every log entry of a job carries its id in the `job_id` named tag, and of a slice in `slice` too, so the
Logs dashboard's "Job id" filter shows every entry of one job. Click a job class, an error or a process on
the Rocket Job dashboard to see its log entries on the Logs dashboard.

## Checking the dashboards

Rails Semantic Logger's `check_dashboards.rb` runs the query of every panel through Grafana, and fails
when any returns an error or no rows. It also follows each panel's links, and runs the release
annotation, so restart the servers once first, at least a minute after they started. With the Rocket Job dashboard and the Logs dashboard that
its links open in a directory of their own:

```sh
mkdir -p tmp/check-dashboards
docker compose -f demo/compose.yml cp rocketjob:/rocketjob_demo/observability/grafana/dashboards/rocket_job.json tmp/check-dashboards/
docker compose -f demo/compose.yml cp rocketjob:/rocketjob_demo/observability/grafana/dashboards/logs.json tmp/check-dashboards/
GRAFANA_URL=http://localhost:3401 ruby ${RAILS_SEMANTIC_LOGGER_PATH:-../rails_semantic_logger}/demo/check_dashboards.rb tmp/check-dashboards rocketjob_demo
```

It reports one failure, on the Logs dashboard: "Show every entry of this trace" finds nothing, since the
demo's jobs run outside any trace, and so their log entries have no trace id.

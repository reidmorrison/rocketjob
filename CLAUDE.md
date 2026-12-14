# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## What this is

`rocketjob` is a Ruby gem: a distributed, MongoDB-backed batch processing system. Jobs are Mongoid documents persisted to MongoDB; servers pull queued jobs and run them across worker threads. There is no Rails app here, only the library plus its test suite. The web UI (Mission Control) and Tabular plugins live in separate gems.

The primary public interface is `RocketJob::Job`; capabilities are added by mixing in modules such as `RocketJob::Batch`. Treat that surface (subclassing `Job`, opt-in mixins, typed fields, `#perform`, queuing/downloading, documented state transitions) as the stable contract; everything under `Plugins`, `Sliced`, and the runtime classes is internal.

## Why this design

Context worth knowing before changing core behavior:

- **Two tiers of jobs.** Simple jobs (`RocketJob::Job`) are conventional background jobs like other frameworks offer. Batch jobs (`include RocketJob::Batch`) are the real point of Rocket Job: a single job's input is uploaded into a dynamically created MongoDB collection, split into slices, and processed concurrently across thousands of workers (often Docker containers). Output is written back to MongoDB the same way.
- **Why MongoDB.** Its atomic `find_and_modify` lets thousands of nodes claim work without colliding, and it spills from memory to disk, which is essential for very large files. Rocket Job was built because Sidekiq/Redis could not scale this way (Redis was single-threaded and could not overflow to disk). **AWS DocumentDB is supported with polling**: the `Event`/`Subscriber` pub-sub mechanism (`lib/rocket_job/event.rb`) tails a *tailable capped collection* by default, and DocumentDB still does not support capped collections (verified June 2026 against AWS docs), so on DocumentDB `RocketJob::Event.listener_strategy = :polling` polls a regular collection with a TTL index instead (since v7). `docs/installation.md` ("AWS DocumentDB") documents it and its settings.
- **Why Mongoid.** Jobs are documents with real, typed, validated fields, not an untyped hash of arguments.
- **Backward compatibility is a priority.** Only break it in a major release, ideally with a deprecation path first. Most forced changes come from breaking changes in MongoDB/Mongoid. When adding persisted fields to a plugin, give them defaults so existing jobs in the database still load.

A class diagram of the core relationships, and the architecture overview, is in [docs/architecture.md](docs/architecture.md) (published as `architecture.html`). `CONTRIBUTING.md` only points to it.

## Commands

Tests require a running MongoDB on `127.0.0.1:27017` (see `docker-compose.yml`: `docker compose up -d`). Test config is `test/config/mongoid.yml` and the suite drops/recreates collections on load. Each git worktree tests against its own database (named in `test/config/mongoid.yml` after the worktree's directory, so `test/performance/batch_benchmark.rb` uses it too), so worktrees can run the suite at the same time; the main checkout and CI use `rocketjob_test`, and `ROCKETJOB_TEST_DATABASE` overrides it. Two runs in the same checkout still share one.

- Run full suite (against current `Gemfile`): `bundle exec rake test`
- Test logs go to `test.log` (not stdout); use it to debug failures.

`rake` with no args runs the full matrix via Appraisal, not a single test run. Don't use bare `rake` for quick iteration.

### Multi-version testing (Appraisal)

CI runs against multiple Mongoid/Rails/Ruby combinations defined in `Appraisals` with generated gemfiles in `gemfiles/`. To target one combination:

- `BUNDLE_GEMFILE=gemfiles/mongoid_9.1.gemfile bundle exec rake test`
- Regenerate gemfiles after editing `Appraisals`: `bundle exec appraisal install`

Test conventions and gotchas are in [test/CLAUDE.md](test/CLAUDE.md), which loads when working under `test/`.

## Architecture

The structure is in `lib/rocket_job/` and [docs/architecture.md](docs/architecture.md). What the code does not explain:

- **Batch categories and slices.** Category schemas, removed options, saved-v7 conversions, and how uploads become slices and workers parse them are in [.claude/rules/categories.md](.claude/rules/categories.md), which loads when working under `lib/rocket_job/`, the batch, category and sliced tests, or `docs/batch.md` and `docs/upgrading.md`; read it before documenting or testing them elsewhere. It is a rules file rather than `lib/rocket_job/CLAUDE.md` because the gemspec packages everything under `lib/`.
- `lib/rocket_job/extensions/` monkey-patches Mongoid/IOStreams/Psych, and leaves the MongoDB driver's command logging to it (and to Rails Semantic Logger in Rails). Notably, **BSON Symbols are deliberately unsupported** (Mongoid/MongoDB deprecated them); `test_helper.rb` raises if a Symbol is serialized. Use the `StringifiedSymbol` type / strings for field values.

## Documentation

User-facing guides are Jekyll markdown in `docs/` (published to rocketjob.reidmorrison.com). The look and feel comes from the `reidmorrison/rm-docs-theme` remote theme: **never add a `docs/_layouts` or `docs/stylesheets` directory**, and keep `jekyll-remote-theme` in `plugins`. The conventions for writing the docs are in [.claude/rules/docs.md](.claude/rules/docs.md), which loads when working on `docs/`, `README.md` or `CONTRIBUTING.md`.

## Sister projects (checked out alongside this repo)

These related gems live next to `rocketjob` on this machine and are frequently referenced when working on docs or behavior. They are separate repos, not part of this gem.

- **`../rocketjob_mission_control`**: the web UI for Rocket Job (gem `rocketjob_mission_control`). It is a **Rails engine** mounted into any Rails app via `mount RocketJobMissionControl::Engine => "..."` in `routes.rb`. Docs refer to it as "Mission Control"; its screenshots live under `docs/images/rjmc/`.
- **`../semantic_logger`** — the logging gem Rocket Job uses (`SemanticLogger`). Its `docs/index.md` is the explicit style model for Rocket Job's rewritten landing page. Canonical site: `https://logger.reidmorrison.com`. The Rails companion is `rails_semantic_logger`.
- **`../iostreams`** (gem `iostreams`) — powers batch `upload`/`download` streaming and the Zip/GZip/encrypted/delimited/fixed-length file handling.
- **`../symmetric-encryption`** (gem `symmetric-encryption`) — the encryption library behind the `encrypted` category serializer and encrypted fields. `RocketJob::Config.load!` optionally loads `config/symmetric-encryption.yml` (3rd arg, defaults to that path).

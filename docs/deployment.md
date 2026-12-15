---
layout: default
title: Deployment
description: >-
  Running rocketjob servers in production: Docker and Capistrano deployments,
  deploying a new version, high-availability MongoDB, multiple servers per host,
  and what to do after.
---

A Rocket Job "server" is the `rocketjob` process, started with `bundle exec rocketjob`, or with
`bin/rocketjob` once `bundle binstubs rocketjob` has created that binstub. It registers itself in
MongoDB, starts a pool of worker threads (10 by default), and pulls queued jobs to run. Deploying
Rocket Job means running one or more of these processes and pointing them at your MongoDB.

You scale by running more servers. There is no central coordinator to install: every server claims
work directly from MongoDB using atomic operations, so you can start and stop servers freely. To
deploy new code, build a new image (or pull new code), stop every server, and start them again on
the new code, see [Deploying a new version](#deploying-a-new-version).

This guide covers the two common ways to run servers, how to deploy a new version, how to make
MongoDB highly available, and the one-time steps to perform after the first deployment. It assumes
you have already configured `config/mongoid.yml` as described in the [Installation Guide](installation.html#configure-mongodb).

**Contents**

* TOC
{:toc}

## Deploy with Docker

Running each server in a self-contained Docker container is the simplest option in most cloud
environments. Configure your platform (ECS, Kubernetes, Nomad, and so on) to run the desired number
of containers and to restart them automatically when they exit. New code is then rolled out by
restarting the containers, and the cluster can be grown or shrunk based on load.

### Step 1: Create a Dockerfile

Add a file named `Dockerfile` to the root of your application:

~~~dockerfile
FROM ruby:3.4

WORKDIR /opt/rocketjob

# Optional: database client libraries. Only needed when jobs read directly
# from MySQL or PostgreSQL (for example a Batch job that uploads an Active Record query).
# Remove this block if your jobs do not touch a relational database.
RUN set -ex \
    && apt-get update \
    && apt-get install -y --no-install-recommends default-mysql-client postgresql-client \
    && rm -rf /var/lib/apt/lists/*

# Copy the application code into the image.
COPY . .

# Install gems, skipping the development and test groups.
RUN bundle config set --local without 'development test' \
    && bundle install --jobs 4 --retry 5 --quiet

# Start a Rocket Job server. Logs go to stdout so the container platform can collect them.
CMD ["bundle", "exec", "rocketjob"]
~~~

Use a Ruby version that Rocket Job supports (3.3.1 or later, 3.4, or 4.0). See
[Compatibility](installation.html#compatibility).

Add `--quiet` to the `CMD` if you would rather log only to a file instead of stdout, for example
`CMD ["bundle", "exec", "rocketjob", "--quiet"]`.

### Step 2: Build the image

~~~bash
docker build -t rocketjob_server .
~~~

### Step 3: Tell the server where MongoDB is

The server reads `config/mongoid.yml`. The challenge in production is supplying credentials and host
names without baking them into the image.

**Local testing.** To run the image against a MongoDB already running on your host (per the
[Installation Guide](installation.html#install-mongodb)), set the MongoDB hostname to
`host.docker.internal:27017` so the container can reach out to the host.

**Production.** Store all configuration in a central store using
[Secret Config](https://config.reidmorrison.com), and override individual settings with environment
variables where needed. Pass environment variables into the container with Docker's
`--env-file` option (see `docker run --help`), or through your orchestrator's secret mechanism.

### Step 4: Run the server

Start a server in the background and remove the container when it exits:

~~~bash
docker run -d --rm rocketjob_server
~~~

Run that command once per server you want in the cluster, or let your orchestrator manage the
replica count.

In a container the server's process id is always 1, so a container that the platform restarts in
place, such as after the out of memory killer killed its server, starts a server of the same name,
its host name and process id, such as `a1b2c3d4e5f6:1`. A server that was killed could not remove
itself from MongoDB: the new server replaces it once it has missed its last 4 heartbeats, 60 seconds
by default, which requeues the jobs that it was running, and until then exits with an error that
names it, so that the platform restarts the container again.

A server that an unexpected error stops, such as a MongoDB error while it refreshes its heartbeat,
lets its workers finish what they are working on and exits with a failure status, so it is also
restarted by a platform that restarts only a container that failed, or by systemd with
`Restart=on-failure`. A server that is stopped, such as with `bundle exec rocketjob --stop`, exits
with success.

### Useful Docker commands

`docker kill` sends `SIGKILL`, which ends the server at once, without removing its server record, so
it is left behind as a zombie: its jobs are requeued only once it has missed its heartbeats and another
server destroys it, or a server of the same name replaces it. Stop a container with `docker stop`,
which lets the server shut down gracefully.

~~~bash
# Open a bash shell in a fresh container
docker run -it --rm rocketjob_server bash

# Open a Rails console in a fresh container
docker run -it --rm rocketjob_server bin/rails c

# List running containers, then attach a shell to one of them
docker ps
docker exec -it <container_id> /bin/bash

# Stop a running container gracefully: Docker sends SIGTERM, and the server stops once its workers
# finish their jobs, or Docker sends SIGKILL once the timeout has passed (10 seconds by default)
docker stop -t 60 <container_id>

# Clean up dangling and untagged local images
docker system prune -f
~~~

## Deploy with Capistrano

For traditional (non-containerized) servers, the recipe below starts and stops Rocket Job processes
over SSH. Each `bin/rocketjob` process runs detached with `nohup`, writing to a log file.

~~~ruby
require "shellwords"

# ====================================
# Rocket Job Server Tasks
# ====================================
namespace :rocketjob do
  desc 'Start rocket_job servers. Optional: HOSTFILTER=server1,server2 count=2 workers=10 include="DirmonJob|WeeklyReportJob"'
  task :start do
    count          = (ENV["count"] || 1).to_i
    # Quoted for the shell, so that a regular expression such as "DirmonJob|WeeklyReportJob" is not a pipe
    include_filter = "--include #{Shellwords.escape(ENV['include'])}" if ENV["include"]
    workers        = "--workers #{ENV['workers']}" if ENV["workers"]
    count.times do
      run "cd #{component_path} && nohup bin/rocketjob --quiet #{include_filter} #{workers} >> #{component_path}/log/rocketjob.log 2>&1 & sleep 2"
    end
  end

  desc "Stop all rocket_job servers on a host. Optional: HOSTFILTER=server1,server2"
  task :stop do
    run "pkill -u rails -f bin/rocketjob"
  end
end
~~~

`pkill` sends `SIGTERM`, which Rocket Job handles as a graceful shutdown: each server finishes the
jobs already in progress before exiting. To stop servers without shelling into each host, use the
event-based command instead, which signals servers through MongoDB:

~~~bash
bundle exec rocketjob --stop
~~~

### Limiting a server to specific jobs

The `--include` flag above restricts a server to job classes matching a regular expression, so you
can dedicate a pool of servers to a heavy or latency-sensitive job class while another pool handles
everything else. The companion `--exclude` and `--where` flags are documented in the
[Programmer's Guide](guide.html#limiting-which-jobs-a-server-runs).

## Deploying a new version

Run every server on the same code. A server only runs the job classes in its own code: a server
still on the old code skips a job of a class that the new code adds, logging an error, and leaves it
queued for a server on the new code, while a job of a class that the new code changes can still run
there with the old code. A major release of Rocket Job, such as v8, can also change how jobs store
their data, in a way that servers on the previous release cannot read. So never let servers on the
old code and the new code run at the same time, as a rolling deployment does when it replaces a few
servers at a time.

Instead, stop every server, then start them all again on the new code:

1. Build and publish the new image, or pull the new code onto each host.
2. Stop every server: click **Stop** above the list on the Servers page of
   [Mission Control](mission_control.html#managing-servers), and confirm that it stops all of them,
   or run:

   ~~~bash
   bundle exec rocketjob --stop
   ~~~

   Each server stops taking new work, lets each of its workers finish what it is working on, such
   as the slice of a batch job, and then exits.
3. Start the servers on the new code. A platform that restarts each container when it exits, from
   the new image, does this step on its own.

No work is lost while the servers are stopped: queued jobs wait, and a running batch job keeps the
slices that are left, which the new servers process from where the old ones stopped.

## High-availability MongoDB

For a small production install, a single MongoDB server alongside the Rocket Job processes is
sufficient. For high availability, run a [MongoDB replica set](https://www.mongodb.com/docs/manual/replication/).

A common setup is two full data-bearing members plus one arbiter, or three full members. Placing one
member in a second data center allows failover across data centers.

If the primary goes down, the replica set elects a new primary automatically. Rocket Job detects the
change, reconnects to the new primary, and continues processing without failed jobs.

Point `config/mongoid.yml` at the replica set by listing all members in the connection URI, for
example:

~~~yaml
uri: mongodb://user:secret@server1.example.org:27017,server2.example.org:27017/rocketjob_production?replicaSet=rs0
~~~

## Running multiple servers per host

A single host can run several Rocket Job servers, each with its own pool of worker threads (10 by
default). Adjust the thread count per server with `--workers`:

~~~bash
nohup bundle exec rocketjob --quiet --workers 10 >> log/rocketjob.log 2>&1 &
~~~

The right number of servers and threads per host is found through load testing. The goal is to
maximize throughput without saturating the host's CPU, memory, or disk, or overwhelming MongoDB.

The web interface, [Mission Control](mission_control.html), is a Rails engine. Mount it into your
Rails application and run it on multiple hosts behind a load balancer for high availability.

## After deployment

### Start the directory monitor

If you use [Dirmon](dirmon.html) to pick up files as they arrive, the directory monitor must be
created once per environment from an application console (`RocketJob::Jobs::DirmonJob.create!`). It
then reschedules itself, so this is a one-time step. See
[Starting the directory monitor](dirmon.html#starting-the-directory-monitor) for the details.

### Monitor MongoDB

Because all coordination happens in MongoDB, watching the database is the best way to observe the
cluster under load. `mongostat` reports per-second operation counts across every member:

~~~bash
mongostat --host localhost:27017 --discover
~~~

Replace `localhost:27017` with one of your MongoDB hosts. The `--discover` flag follows the rest of
the replica set automatically.

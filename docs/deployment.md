# Deployment

This app is designed to run from environment variables only. Do not use Rails
encrypted credentials in production deployments.

See `docs/environment.md` for the central environment-variable index.

## Container Builds

The Dockerfile uses Docker Hardened Images. Run `docker login dhi.io` before
building locally. GitHub Actions requires `DHI_USERNAME` and `DHI_TOKEN` secrets
with read access to the registry. Fork pull requests do not receive these
secrets. On fork pull requests, [`docker_validate`](../.github/workflows/ci.yml)
compares the Docker build context before and after the PR merge using the
effective Docker ignore rules. Docker builds are skipped when the context and
build configuration are unchanged. The separate `lint` job checks YAML on
forks without DHI credentials. Changes to Docker inputs require validation on a
trusted branch. For such a contribution, a maintainer should:

1. Create a branch in this repository from the current base and apply the
   reviewed commits. Review all code and build instructions before running it
   with access to repository secrets.
2. Open a pull request from that branch and wait for its `docker_validate` job
   to build and smoke-test both images. The branch must have the DHI secrets
   available to CI.
3. Merge only after the checks pass for the final pull request revision and
   current base. If either changes, repeat the verification. The original fork
   check remains failed; the maintainer pull request is the merge path.

This is a maintainer-enforced procedure unless repository rules require
`docker_validate` before merging and restrict bypasses.

The `ruby-image-pins` CI check compares both DHI digests against the registry
when the Dockerfile's Ruby version or image pins change. Make this check
required on the default branch and restrict bypasses so an absent or failed
result blocks merging. Publication also requires the check to pass.

The `stable` production channel and the `test` workflow runtime follow verified
default-branch builds. Pin a digest for deployment. Full commit SHA tags and
build attestations identify the source revision.

GHCR updates the two channel tags in separate writes. If publication fails,
start a fresh CI run on the current default branch with `publish` enabled.

The image runs as UID/GID 1000. Mounted writable directories must permit that
user to write, unless the deployment explicitly selects a compatible user and
group. The runtime image has no shell or package manager.

## Required Runtime Environment

- `SECRET_KEY_BASE`: required for production runtime processes. Generate with
  `bin/rails secret`.
- `R3X_DATABASE_URL`: required PostgreSQL database URL for production.
- `R3X_WORKFLOW_PATHS`: required by jobs processes and combined Puma. See
  [workflow catalog configuration](environment.md#workflow-runtime) for the catalog
  requirements and CLI commands that use it. An invalid catalog prevents scheduler startup.
- `GOOD_JOB_SHUTDOWN_TIMEOUT`: optional graceful shutdown timeout
  for GoodJob. Defaults to `900` seconds in production. Clustered Puma running GoodJob
  requires a nonnegative timeout and adds it to Puma's worker shutdown budget.
- `R3X_LOG_FORMAT=json` or `plain` (default `plain`): controls app log output
  format. Structured JSON is required for the dashboard log view.
- `R3X_LOGS_PROVIDER=victorialogs` and `R3X_VICTORIA_LOGS_URL`: optional
  dashboard run-log integration.
- `R3X_RUNTIME_PROFILE=jobs`: internal jobs-only boot profile used by
  `bin/jobs-worker` and `bin/jobs-scheduler`. Do not set this in the chart; the
  entrypoint command is the source of truth.
- `R3X_RUNTIME_PROFILE=workflow_cli`: internal headless profile used only by
  `bin/workflow`. Do not set this in the chart either; this is a command-owned
  CLI profile, not a deployment mode.

### Production database TLS

Configure TLS in the deployment. For TCP connections, use `sslmode=verify-full` in
`R3X_DATABASE_URL` or set `PGSSLMODE=verify-full` and provide a trusted CA.
An explicit URL mode takes precedence over `PGSSLMODE`. Without either setting,
libpq normally uses `prefer`, which allows a plaintext connection.

## Kubernetes Process Layouts

### Preferred Split Deployment

Run separate controllers or Deployments for the web process, workers, and
scheduler:

- Web: `./bin/web`
- Worker: `./bin/jobs-worker`
- Scheduler: `./bin/jobs-scheduler`

This is the preferred Kubernetes layout because web scaling, queue execution,
and recurring scheduling have separate lifecycle and resource needs. The worker
entrypoint loads workflow classes but skips recurring task ownership. The
scheduler entrypoint loads workflows and schedules recurring tasks. Both
entrypoints also enable the internal `jobs` boot profile, which keeps eager
load enabled in production while trimming the boot surface to the Active Job /
Active Record runtime instead of the dashboard web stack. The jobs profile also
removes the app's `config/routes.rb` and `config/routes/**/*` from Rails path
registration before initialization, so jobs never evaluate the web routes file
at boot. Rails still eager-loads some framework controllers during production
boot, so the jobs profile also keeps `ActionController::Base.include_all_helpers`
disabled to avoid helper-path scans pulling web-only constants back in.

GoodJob loads the cron schedule when each scheduler starts. For catalog updates that change
triggers, stop every process running the old schedule before starting the new scheduler revision.
This includes combined Puma processes. An older process can continue firing a removed trigger
even after the new revision has stopped advertising it.

Use a single scheduler with a stop-before-start rollout (for example, Kubernetes
`Recreate`). The unique index on `(cron_key, cron_at)` protects a retained occurrence
of the same key. Two revisions using different keys can both enqueue work.
Check jobs already queued under old keys before removing triggers.

By default, occurrences missed while the scheduler is down are skipped. Record the
last occurrence and reconcile any gaps. GoodJob can look back on startup with
`GOOD_JOB_CRON_GRACEFUL_RESTART_PERIOD` in seconds. Review this separately for a
fresh database, a new trigger or a schedule change. With no retained history it can
enqueue past occurrences. Keep the lookback within the retention window and check
for prior deliveries before enabling it.

### Single-Process Puma Deployment

Plain `bin/rails server` defaults to the combined web, GoodJob, and workflow process. For an
explicit web-only process, use:

```sh
bin/web
```

The default combined process needs `R3X_WORKFLOW_PATHS`; do not also run a separate jobs scheduler
that owns recurring scheduling. `bin/web` owns its web-only setting and does not need a workflow
mount.

### Generic Jobs Entrypoint

`bin/jobs` loads the workflow catalog and runs GoodJob workers and cron together.
Set `JOB_THREADS` to size both the worker and its database pool. GoodJob CLI overrides
that require more connections per process than the available pool fail at startup.
Combined Puma also checks that a finite database pool can serve both web and job threads.
Budget one additional PostgreSQL session per GoodJob notifier outside the Active Record pool.

### Switching from Solid Queue

1. Pin and test matching engine and catalog releases, including images used for
   catalog checks. Moving tags can change as soon as the engine merges. Replace
   Solid Queue APIs such as `limits_concurrency` in the matching catalog. To queue
   all submissions and limit simultaneous attempts, use a shared GoodJob label,
   `apply_label: true` and `perform_limit`. An enqueue limit can reject submissions.
   Verify retries and continuations, which can release the slot between attempts.
2. Pause all submissions and the old scheduler. Drain ready, claimed, blocked and
   delayed jobs, retries, continuations and dashboard requests with the old workers.
   Reconcile failed jobs and uncertain external writes. Record the last scheduled
   occurrences, stop all old writers and keep the old database and a verified backup.
3. Provision an **empty PostgreSQL database**. Verify the target identity and absence
   of legacy queue tables before preparing it. An in-place `db:prepare` can leave
   both backends in the same database with work stranded in the old tables. Point
   `R3X_DATABASE_URL` at the new database and run `bin/rails db:prepare` once before
   starting services. Verify roles, schema and routing. Queue history starts empty.
4. Before enabling work, reconcile each workflow's unfinished deliveries, including
   pending attempts and confirmed responses saved in jobs or Solid Cache. Verify
   source acknowledgments separately. Restore the required cache entries, including
   `ctx.durable_set` markers, with their namespace, encoding and remaining lifetime,
   or rebuild them from verified outcomes. A missing marker cannot establish that
   a send failed. Verify that a known delivery is skipped and an unknown outcome is
   held for reconciliation. Keep affected workflows disabled until then.
5. Switch scaler and monitoring database targets, permissions, queries and alerts
   together. A fleet scaled to zero must wake for dashboard requests as well as due
   workflow jobs. Include interrupted work awaiting recovery and test scale-down
   during long runs. Set `GOOD_JOB_SHUTDOWN_TIMEOUT` per role below its termination
   grace period with time for process exit. Check the queue after shutdown.
6. Start the matching scheduler, workers and web. Verify the expected triggers,
   actual cron inserts, worker pickup and a dashboard run without external effects
   before reopening submissions. The first occurrence has no previous history in
   the new database.

#### Rolling back the switch

Stop new submissions, schedulers and writers first. Check for work accepted on
the new side. If there was none, restore the pinned old engine, catalog, database
URL, scaling and monitoring configuration together. Restore one scheduling owner.

After new writes, preserve both databases and reconcile requests, queued work,
cache entries and external receipts since the cutover. Resolve uncertain outcomes
with the destination before retrying. Update the returning system with verified
state before resuming, or repair the new deployment in place. Switching images,
restoring an older backup or rolling back migrations cannot reverse deliveries.

## Database Preparation

If an existing installation used SQLite, stop its writers and decide which data
to transfer to PostgreSQL before upgrading. Keep the SQLite files until the
required data has been verified in PostgreSQL.

Prepare the database before starting the scheduler or workers.
`bin/setup` does this for local development, and `bin/docker-entrypoint` runs
`bin/rails db:prepare` before the runtime command. When starting a runtime command
directly, run `bin/rails db:prepare` first for the same environment.

Schedulers and workers check for GoodJob tables and read the settings and
process schema at startup. Before starting cron the scheduler
issues a zero-row insert to check queue write access and the unique cron index.
Even without advisory heartbeat, GoodJob recovers inactive processes. The
scheduler needs to update jobs, release and promote concurrency claims and
delete stale process rows. Advisory heartbeat also needs process registration
and updates. Workers check grants for jobs, executions, processes and claims.
With either automatic cleanup interval enabled, they also need to read and
delete expired jobs, executions and batches. A zero-row update verifies a
writable connection. Combined processes validate worker access before
starting cron.

A missing database, a failed queue check or an invalid catalog aborts startup.
These checks do not exercise callbacks or guarantee later dispatch.

### Dashboard schedules

Combined Puma reads its own GoodJob cron entries. In the
[split deployment](#preferred-split-deployment), set
`GOOD_JOB_PROBE_PORT=7001` on `bin/jobs-scheduler` and
`R3X_SCHEDULER_URL=http://scheduler:7001` on `bin/web`. Use the scheduler's
internal service name. The probe listens on all interfaces without
authentication. Limit access to web and health checks and keep it off public
ingress.

A single-process `bin/jobs` can also serve this endpoint. In GoodJob cluster
mode the supervisor owns the probe and reports subprocess health only.
Before upgrading a `bin/web` and forked `bin/jobs` installation, switch to
`bin/jobs-scheduler` and `bin/jobs-worker` to retain dashboard schedules.
Keep the worker concurrency on `bin/jobs-worker`. Stop the combined jobs
process before starting the dedicated scheduler.

`GET /schedules` returns the configured trigger keys, classes, cron expressions,
queues and priorities. It omits job arguments and workflow payloads. Monitor
[actual dispatch](#scheduler-health) separately. Web fetches schedules at
most once per request. DNS waits up to one second per candidate name on
each nameserver. An absolute service name ending in a dot avoids DNS search
suffixes. The HTTP request has its own one-second timeout. An empty array
is valid.

The workflow key in each cron entry identifies the workflow even when the
class name changes. The scheduler is authoritative for that mapping. Web
rejects duplicate trigger keys and conflicting class mappings. Run request
URLs use the recorded class name so polling still works without the scheduler.
During an outage, history groups runs by their recorded class names.

When web cannot load a valid schedule, the dashboard shows a warning and
recorded workflows. Run now returns HTTP 503 until the scheduler responds
again. A workflow with no retained run is visible only while its schedule is
available. Status polling, log refreshes and reruns of failed jobs use
recorded data without contacting the scheduler.

#### Removing the old dashboard table

Fresh installs have no `r3x_recurring_tasks` migration. On existing databases,
`db:prepare` leaves the old table and its migration record in place.

1. Pause new dashboard submissions. Check pending requests in all queues.
   Replace the scheduler using the stop-before-start procedure above. Switch
   web and workers to the new release. Wait for old processes to exit, including
   any entrypoint that could run the old `db:prepare`.
2. Verify the private endpoint from web, compare the keys and queues with the
   dashboard and confirm actual cron inserts. Reconcile any missed occurrences.
3. Using the **previous release** against the same database, run
   `bin/rails db:migrate:down VERSION=20261202111642` once. This reverses only
   the dashboard snapshot migration. Check that the table and migration record
   are gone, and that run history and scheduling still work. Resume submissions.

For rollback after cleanup, stop the new processes and run
`bin/rails db:migrate:up VERSION=20261202111642` with the previous release.
Verify the unique index on `key`. A missing unique index makes `upsert_all`
raise `ArgumentError` before issuing SQL. Restart the old scheduler to repopulate
the table before bringing back the old dashboard.

## Vault Secrets

The built-in Vault loader is optional. It supports two auth modes.

Default token auth:

```sh
R3X_VAULT_ADDR=http://vault.kube-system:8200
R3X_VAULT_TOKEN=<renewable-token>
R3X_VAULT_SECRETS_PATH=secret/data/env/r3x
```

Recommended Kubernetes auth for in-cluster workloads:

```sh
R3X_VAULT_ADDR=http://vault.kube-system:8200
R3X_VAULT_SECRETS_PATH=secret/data/env/r3x
R3X_VAULT_AUTH_METHOD=kubernetes
R3X_VAULT_KUBERNETES_ROLE=r3x
R3X_VAULT_KUBERNETES_AUTH_PATH=auth/kubernetes
R3X_VAULT_KUBERNETES_TOKEN_PATH=/var/run/secrets/kubernetes.io/serviceaccount/token
```

At boot, if `R3X_VAULT_SECRETS_PATH` is set, the app treats Vault bootstrap as
intentional and reads that KV v2 path into `ENV`. Keys starting with `R3X_` are
rejected so app-internal configuration does not come from the secret payload.

If `R3X_VAULT_SECRETS_PATH` is set and `R3X_VAULT_ADDR` is missing, Vault is
skipped. If `R3X_VAULT_ADDR` is set but the selected auth mode is invalid or
incomplete, boot fails fast with an error instead of silently continuing without
secrets.

With Kubernetes auth, the app does not get a Vault token from Kubernetes. It
gets a Kubernetes service account JWT from the pod filesystem, by default from
`/var/run/secrets/kubernetes.io/serviceaccount/token`, or from
`R3X_VAULT_KUBERNETES_TOKEN_PATH` when overridden. The app sends that JWT and
`R3X_VAULT_KUBERNETES_ROLE` to Vault at
`v1/<R3X_VAULT_KUBERNETES_AUTH_PATH>/login`.

Vault validates the JWT against its configured Kubernetes auth backend and, if
the role bindings match, returns a Vault client token in the response `auth`
payload. The app caches that Vault token only in-process and uses it for the
subsequent Vault API calls in that process. A pod restart naturally performs a
fresh Kubernetes login.

Use `R3X_SKIP_VAULT_ENV_LOAD=true` only for diagnostics or other operator tasks
that must boot Rails even when the Vault token is broken.

### Kubernetes Auth Notes

- Keep `automountServiceAccountToken: true` on pods that must bootstrap secrets
  from Vault through Kubernetes auth.
- Bind the Vault Kubernetes role to the dedicated service account used by the
  workload.
- Scope the Vault policy to the exact paths the app needs, for example
  `secret/data/env/r3x`.
- `just vault_check` works with both auth modes and is read-only.

## Operations

### Worker interruption

The dashboard displays GoodJob’s recorded job state. After an abrupt worker exit a job may
still show `Running` while the worker is down. When a worker picks up the abandoned attempt,
R3x marks the workflow failed before running its code again. Reconcile any external writes
before requesting a rerun. Jobs that saved a continuation and queued their next execution
during graceful shutdown resume normally.

### Scheduler health

In production a scheduler with zero execution threads may have no process row by
default. To monitor it in PostgreSQL, set `GOOD_JOB_ADVISORY_LOCK_HEARTBEAT=true`
on the scheduler and use a connection that retains its session. Check an active
process with `cron_enabled` when schedules are expected. Follow
`GoodJob::Process.active` for lock ownership and expiry. A stale record can outlive
its process. Workers can legitimately scale to zero.

On the optional internal GoodJob CLI probe port, `/status/started` checks the
execution pools and `/status/connected` also checks the notifier. Both can stay
green while cron writes fail. Monitor `GoodJob background task failed` and
`Notifier errored`, missing metrics and actual `good_jobs` occurrences by
`cron_key` and `cron_at` against the deployed schedule. Track worker attempts,
terminal workflow outcomes and admission failures separately. Verify prior work
and deliveries before making up a missed occurrence.

### Dashboard Access

The dashboard intentionally has no application-level authentication. Keep it on a private network
or place it behind a trusted authentication proxy such as TinyAuth. Authentication and access policy
remain deployment concerns so the workflow engine does not grow a second user system.

Local checks from this repo:

```sh
just vault_check
```

`just vault_check` prints sanitized token metadata, capabilities, and
configured secret key names. It does not renew the token and it does not print
the token or secret values.

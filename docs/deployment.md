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
  requirements and CLI commands that use it. Scheduling validates the catalog before
  updating persisted tasks, so a bad mount cannot sweep them.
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
after a new scheduler has removed its dashboard entry.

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

### Switching from Solid Queue

1. Check mounted workflow packs for Solid Queue APIs such as `limits_concurrency`.
   Migrate those declarations to GoodJob concurrency rules in the catalog release paired with this engine.
   Update autoscaling and monitoring queries that read Solid Queue tables, and carry any
   configured shutdown timeout over to `GOOD_JOB_SHUTDOWN_TIMEOUT`.
2. Pause submissions and the old scheduler. Drain workers, including delayed retries and
   continuations. Stop all old processes and retain the old database or a verified backup
   until delivery state has been reconciled.
3. Provision an empty PostgreSQL database for this release. Set `R3X_DATABASE_URL` to it and
   run `bin/rails db:prepare`. The new schema contains GoodJob, workflow trigger metadata and
   Solid Cache. Queue history and pending jobs start empty.
4. Before starting any process that runs cron or accepting workflow submissions, identify
   workflows that use Solid Cache to track deliveries, including `ctx.durable_set`. Restore
   and verify the required state in the new database, or reconcile already delivered items
   against each affected source and rebuild its completion markers. Keep affected workflows
   disabled until this check passes.
5. Start the new scheduler, workers and web. Check that the dashboard lists the expected
   triggers and a test run completes before reopening submissions. Each trigger's first run
   starts with no previous scheduled occurrence.

## Database Preparation

If an existing installation used SQLite, stop its writers and decide which data
to transfer to PostgreSQL before upgrading. Keep the SQLite files until the
required data has been verified in PostgreSQL.

Prepare the database before starting a process that synchronizes recurring tasks.
`bin/setup` does this for local development, and `bin/docker-entrypoint` runs
`bin/rails db:prepare` before the runtime command. When starting a runtime command
directly, run `bin/rails db:prepare` first for the same environment.

Recurring-task synchronization errors propagate and abort startup. Missing databases
or queue tables are errors at this stage, just like invalid SQL or missing database
permissions; the process does not continue with scheduling silently skipped.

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

GoodJob logs cron dispatch failures as `GoodJob background task failed`. Check the expected
trigger and its run history before making up a missed occurrence.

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

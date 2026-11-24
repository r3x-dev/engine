---
name: r3x-runtime
description: Modify R3x process entrypoints, runtime profiles, raw SQL or SQLite/PostgreSQL adapters, Compose/CI PostgreSQL services, or Dockerfile Ruby versions and DHI digests. Do not use for workflow pack authoring.
---

# R3x Runtime

Before changing process entrypoints or profiles, also read [workflow loading and scheduling rules](../r3x-workflows/references/runtime.md).

## Runtime Profiles

- `bin/jobs-worker` and `bin/jobs-scheduler` set `R3X_RUNTIME_PROFILE=jobs`; this headless profile skips routes/web gems/helpers and ignores `lib/r3x/workflow/cli.rb`.
- `bin/workflow` (and the `Dockerfile` `test` target) sets `R3X_RUNTIME_PROFILE=workflow_cli`; it is headless but keeps `lib/r3x/workflow/cli.rb`.
- `bin/web` is the explicit web-only entrypoint. It disables Solid Queue in Puma and does not load workflow packs.
- These profiles are command-owned internals, not deployment knobs.
- Prefer separate web, worker, and scheduler processes in production. Plain `bin/rails server` defaults to the combined process, which loads workflow packs and owns Solid Queue scheduling. Use `bin/web` for an explicit web-only process; do not run a separate jobs scheduler with the combined process.

## Database and SQL

- Raw SQL must support both SQLite and PostgreSQL unless explicitly adapter-branched.
- Do not write DB-specific SQL strings directly without an adapter branch and a clear unsupported-adapter error.
- Prefer DB-side filtering, deduplication, ranking, aggregation, and `UNION` over loading many rows and shaping them in Ruby.
- Tests use SQLite by default. Set `R3X_TEST_DATABASE_URL` to exercise PostgreSQL; `just test-postgres` provides the local acceptance path, and CI runs both adapters.
- Keep the Compose and CI test services on PostgreSQL 18 with the same image digest. Treat a PostgreSQL major upgrade as a separate decision.

## Ruby Version Updates

- `Dockerfile ARG RUBY_VERSION` owns the Ruby version; the CI setup action reads it for runner-native jobs.
- Keep both DHI image digests aligned with the version. The Renovate Ruby workflow updates them when the version changes.
- Ruby patch and minor updates can automerge when CI passes on the revision with both DHI digests aligned. Keep major upgrades manual.
- When bumping Ruby, update the Dockerfile version and both digests together and rebuild the Docker `production` target.

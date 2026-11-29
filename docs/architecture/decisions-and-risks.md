# Workflow admission and scheduling: decisions and risks

Scope: the live dashboard admission path and recurring-task synchronization.
Dashboard polling remains a separate pull request. This record covers design
decisions; the pull request checks and description own the final CI results.

## Confirmed bugs fixed

- **Admission replay:** a request could enqueue a workflow, lose its worker before
  acknowledgment, and enqueue another initial fragment on replay. A unique durable
  receipt now commits with the initial queue insert. Replays skip work even after
  queue history is removed. The receipt shares Solid Queue's connection by
  inheritance, and queue `active_job_id` remains nonunique for continuations.
- **Partial admission failure:** an enqueue callback could fail after the child
  was inserted. A transaction/savepoint now rolls back the child, receipt and
  concurrency state together. A completed-transaction result distinguishes success
  from a swallowed `ActiveRecord::Rollback`, including commit callbacks, so the
  request cannot finish with no child. Deferred/foreign-adapter
  enqueue is rejected before it can violate the atomicity contract.
- **Swallowed inner rollback:** an `around_enqueue` callback can roll back its
  savepoint while Active Job retains success flags and a provider ID. Admission
  now verifies the matching queue row before accepting those flags. The fresh
  independent review identified this case; a real callback regression covers it.
- **Concurrent schedule creation:** two schedulers could both observe a missing
  recurring task and one would fail on the unique key. Rails' `find_or_create_by!`
  recovers that conflict, and only engine-owned scheduling fields are updated.
  Validation, operator metadata and stale-task rollback are preserved.

Regression tests exercise the real queue, repeated serialized requests, callback
failure/rollback, retained receipts, adapter boundaries and concurrent database
connections. The scheduler test forces both PostgreSQL reads before either insert;
SQLite skips that test because its preceding write serializes that interleaving.

## Structural cleanup

`task_definitions` supplies both schedule persistence and configuration export.
It preserves the early skip for workflows with no scheduled triggers. No new
dependency, API response shape, generic retry framework or CI workflow is needed.

## Behavior changes and deferred decisions

- The new receipt table must be migrated before workers start. First deployment
  requires finishing or reconciling old admission requests; there is no backfill,
  historical inference or automatic cancellation. See the admission rollout in
  `docs/deployment.md`. Receipts have no automatic expiry.
- Dashboard admission requires immediate enqueue on Solid Queue. External effects
  inside enqueue callbacks are not made transactional by this change.
- A static recurring-task key collision remains an error with rollback, but Rails
  conflict recovery can raise `RecordNotFound` instead of `RecordNotUnique`.
- Different scheduling catalogs remain mutually exclusive owners of one database.
  Merging catalogs or selecting a winning deployment requires an explicit product
  and deployment contract; the creation-race fix does not decide that policy.
- The lower-priority `bin/lint-r3x` class-resolution defect and formal-verification
  tooling remain outside this PR. No TLC/Lean result or production observation is
  claimed. CI database regressions enforce the invariants changed here.

## Local verification constraints

`just setup` exited 127 because `just` is unavailable. `./dockerized.sh setup` and
the focused admission test command both exited 1 before execution because Docker
is unavailable. The repository prohibits host-runtime fallback, so no local
Ruby test, red/green run, schema generation or lint result is claimed. The schema
snapshot was updated alongside the migration and requires CI verification.

The user explicitly requested this PR after the local test limitation had been
reported. Publish as draft, run the existing SQLite/PostgreSQL and Docker CI gates,
and complete a fresh independent review. Migration and merge require human review;
no merge or deployment is authorized.

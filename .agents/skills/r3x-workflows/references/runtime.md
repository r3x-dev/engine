# Runtime and structure

Read before adding a pack or changing its loading, scheduling or lifecycle.
Sources: [Base](../../../../lib/r3x/workflow/base.rb),
[DSL](../../../../lib/r3x/workflow/dsl.rb),
[PackLoader](../../../../lib/r3x/workflow/pack_loader.rb),
[entrypoints](../../../../lib/r3x/workflow/entrypoint.rb),
[runtime profiles](../../../../config/runtime_profile.rb).

## Pack ownership and loading

- Put workflow entrypoints in a catalog's `<pack>/workflow.rb`, subclass
  `R3x::Workflow::Base`, declare triggers with the DSL and implement `run`.
  The engine owns reusable protocols/clients; packs own source-specific payloads.
- Workflow packs are loaded explicitly by process entrypoints via
  `R3x::Workflow::PackLoader` into `R3x::Workflow::Registry`, not globally during
  Rails boot. Catalog entrypoints load from `R3X_WORKFLOW_PATHS`. Use
  `bin/workflow list` / `info <key>` for discovery, not static job discovery. The
  CLI's `run` command requires a direct path to `workflow.rb`.
- `bin/jobs*`, `bin/workflow list`, `bin/workflow info <key>`, and combined Puma
  require `R3X_WORKFLOW_PATHS` to point to existing directories containing at least
  one `workflow.rb` in total. Scheduling validates the catalog before updating
  persisted tasks so a broken or empty mount cannot sweep them.
  An explicit web-only process has no catalog dependency. Enabled entrypoints must
  resolve to distinct workflow classes across all selected directories; conflicts
  fail before any pack is evaluated. The registry is replaced only after all
  enabled entrypoints load; loading errors preserve the previous registry and stop
  schedule synchronization. `PackLoader.load!(rebuild_registry: true)` still uses
  Ruby `require`; it is not same-process source reload.
- To disable a pack, put `# r3x:disable Reason for disabling` near the top of its
  entrypoint. The loader skips its require, registration and scheduling.
- Worker/scheduler and workflow CLI profiles are headless. They skip routes, the
  web-only gem group and app helper scanning; the CLI profile retains its CLI class.
  Do not enable the web stack merely to use a helper in a workflow.
- Renaming/removing a class can strand queued jobs serialized with its old name.
  Inspect pending jobs and explicitly reconcile old work before rollout.

## Steps and lifecycle

Workflow instances are real `ApplicationJob`s with `ActiveJob::Continuable`.
Use `ctx` for execution data and client access; it is available during `perform`
and `run`, not as a boot-time configuration object. Do not override `perform`.

Use `step` for actual resumable work boundaries. Do not assign its return value:

```ruby
events = events_for_run
step :process_events do |step|
  process_events(events, step)
end
```

`events_for_run` and `process_events` are pack-owned methods, not engine APIs.
Before writing them, read [state and delivery](state-and-delivery.md): the original
input must survive resume even if an upstream source changes.

Use `isolated: true` when a step should run in a separate execution after previous
progress is serialized. Pair it with workflow-specific `resume_options` for queued
waits instead of sleeping inside a worker. Keep steps meaningful rather than
wrapping every line. If a workflow sees `true.select` or `nil.select`, inspect
whether it mistook a step result for source data.

`condition :eligible?, reason: "Not eligible"` uses an instance predicate and runs
only on initial execution. A false result skips the run and logs the reason;
conditions are not reevaluated on a continuation.

Use `on_complete` only for small final side effects, such as an authorized success
ping. Callbacks run in declaration order after `run` returns successfully. They
do not run when a condition skips, execution raises or Continuable interrupts.
A callback failure fails the workflow.

Do not design `run` around a special return/status hash unless explicitly asked.
Its incidental return value is allowed; observe completion through logs, saved
state and actual downstream results.

`ctx.execution.previous_run_at` returns the latest retained recurring occurrence
strictly before this run's scheduled occurrence, including on resume. If the
current occurrence is absent (for example, a manual run or purged queue history),
it returns the latest retained occurrence instead. `first_run?` means this query
returned `nil`. These helpers describe enqueue history, not successful completion
or a permanent first-ever flag. Use workflow-owned durable state for those decisions.

## Scheduling

Give every declared trigger a stable semantic `key:`, including manual triggers:

```ruby
trigger :schedule, key: :daily, cron: "0 8 * * *"
trigger :manual, key: :refresh
```

Keep the key when changing cron, timezone or declaration order. Names must satisfy
the [trigger-key validator](../../../../lib/r3x/validators/trigger_key.rb);
duplicate identities within a workflow fail at declaration. Avoid names derived
from schedules, dates or positions.

The engine retains hash identities for legacy declarations without `key:`.
Adding a key for the first time, renaming it or removing a trigger changes its
identity: finish or explicitly reconcile old queued and resumable jobs before
rollout. Old hashes are not automatically mapped to new names.

Check the [schedule trigger](../../../../lib/r3x/triggers/schedule.rb) when changing
timezone handling. `timezone:` accepts IANA or Rails names and normalizes Rails
names. Choose either an explicit timezone argument or a timezone embedded in cron;
specifying both fails. Otherwise `R3X_TIMEZONE` supplies the default; a timezone
already embedded in cron takes precedence over that environment default.

`R3x::RecurringTasksConfig.schedule_all!` builds the GoodJob cron schedule and
synchronizes trigger metadata for the dashboard. Each scheduler loads its catalog
at startup. Stop schedulers using the previous schedule before starting the new revision. Trigger file names, constants,
and supported types must stay aligned with `lib/r3x/triggers/*.rb`.

Scheduling requires a prepared database (`bin/setup`, `bin/rails db:prepare`, or
the Docker entrypoint). Fail startup on invalid catalogs or unavailable queue
storage. If only the dashboard snapshot write fails, log the failure, recheck
GoodJob and keep cron running. Follow the
[dashboard sync procedure](../../../../docs/deployment.md#dashboard-schedule-sync)
before resuming submissions.

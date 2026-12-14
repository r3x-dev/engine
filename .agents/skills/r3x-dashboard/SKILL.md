---
name: r3x-dashboard
description: Implement or diagnose the R3x dashboard UI, run history, activity counts, VictoriaLogs log views, or web-to-worker workflow admission. Do not use for GoodJob worker execution or workflow pack logic.
---

# R3x Dashboard

Before changing dashboard SQL, read [Database and SQL](../r3x-runtime/SKILL.md#database-and-sql).

- The default local UI is the server-rendered dashboard at `/`.
- Combine GoodJob runs with the [loaded schedules](../../../docs/deployment.md#dashboard-schedules). Distinguish an unavailable scheduler from a successfully loaded empty schedule. During a probe outage, keep history and reruns available and block new Run now requests.
- Let dashboard database errors propagate to Rails error handling. Do not turn failed queries or a missing database/schema into empty collections; empty states require successful queries.
- Overview and history share `Dashboard::Run.recent`. Filter, order, and limit runs in SQL and break equal activity timestamps with the job ID. GoodJob stores a run in one job row and records attempts in its executions table.
- Activity counters aggregate in SQL with the same logical run key as history. Recent activity counts job or execution activity in the requested time window; it is independent of the history limit.
- Dashboard queue boundaries are `Dashboard::Run`, `Dashboard::EnqueueRequest`, `Dashboard::Schedules`, and `Dashboard::DirectWorkflowEnqueuer`.
- Web-only pods do not load workflow packs. `POST /workflows/:workflow_key/runs` persists an admission request through `Dashboard::DirectWorkflowEnqueuer`; workers enqueue the real workflow through Active Job so its callbacks and concurrency limits apply. Keep request state visible separately from workflow results: successful admission does not mean successful execution.
- Logs are optional and read-only. `R3X_LOGS_PROVIDER=victorialogs` reads `R3X_VICTORIA_LOGS_URL`; missing config or query failures must not break main pages.
- Dashboard authentication is deployment-owned. Keep the web surface private or behind an authentication proxy; do not add an application user/auth system unless that product boundary changes explicitly.
- `R3X_LOG_FORMAT=json` emits structured logs with explicit levels for dashboard log views; `plain` is standard Rails text. Unsupported values raise on boot. Do not infer levels from message regexes.

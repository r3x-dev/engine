# Instructions

This is a Rails API app for the `r3x` Ruby-native workflow engine. Keep changes small, boring, and easy to maintain. Prefer the simplest DHH/Sandi-friendly production code first; tests and tooling should validate that design, not force extra production seams.

Do not add backward-compatibility layers, version markers, migration branches, or
fallbacks for old jobs or formats unless explicitly required. Prefer a controlled
rollout, such as finishing in-flight work before deployment; incompatible old state
should fail visibly rather than be silently converted or reconstructed. Identify
affected state and the rollout boundary. Do not cancel jobs without authorization.

## Agent Workflow

- Run local agent commands through an existing `just` recipe or `./dockerized.sh COMMAND [ARG...]`. Direct runner invocations preserve the caller's directory inside this checkout; `just` recipes run at the project root. Run Rails and workflow commands from the root so `.env` and relative catalog paths resolve consistently.
- Use `just setup` for an unprepared checkout, after changing the development image, or after deleting caches. It prepares Docker images, locked gems, formatter plugins, SQLite, and Git hooks. Reuse the prepared environment for routine tasks. Ordinary tasks must not build images, pull service images, or fall back to host tools. dprint owns its plugin cache and may download a missing plugin; do not add a custom downloader.
- Bundler-backed development commands automatically install missing locked gems in the project bundle. Keep the lockfile frozen during ordinary commands; dependency updates remain explicit. Let installation failures stop the command. Production uses gems prepared during image builds and must not auto-install at startup. Standalone commands must not require application gems.
- Docker must run rootless or rootful without user namespace remapping. Use `./dockerized.sh compose ...` for explicit service administration. Do not source the runner or add project wrappers to `PATH`.
- CI runners keep native `bin/` commands and explicitly prepare formatter plugins with `bin/dprint install` before checking. Editor/LSP integration is deferred. Follow [Development](README.md#development) for explicit dependency updates and user-facing local command examples.

- Do not commit, push, open PRs, or merge unless the user explicitly asks.
- During implementation and user-review iterations, do not automatically rerun validation after every edit, except for the focused Codex hook in [.codex/hooks.json](.codex/hooks.json). Review and trust that hook with `/hooks` after `just setup`; do not duplicate its Ruby lint check manually. Run only focused checks when they are needed to develop or diagnose the change, such as a bug fix's red/green regression test. Do not run `just ci`, `bin/ci`, or another full-suite validation unless the user explicitly asks; present the changes for review first.
- Treat the user's request to commit the reviewed changes as approval and as the signal for full validation. Invoke the requested commit and let the pre-commit hook run `just ci` before the commit is created. Do not run `just ci` manually immediately before `git commit`, because that duplicates the hook; run it manually only when the hook is disabled or the user explicitly asks.
- If the pre-commit validation fails, fix validation-only issues and retry the commit until it passes unless the user accepts the known failure. Return changes that alter behavior or scope for user review before retrying the full validation gate.
- The pre-commit hook intentionally runs the full local `just ci` suite across the Ruby and JavaScript containers while it remains reasonably fast. Keep failures close to the change, use the same acceptance gate before a commit exists, and avoid making remote CI the first feedback loop. Do not narrow this hook to targeted lint or tests without an explicit project decision; revisit only when its runtime materially disrupts normal commits. This follows the local-CI reasoning in [DHH's write-up](https://world.hey.com/dhh/we-re-moving-continuous-integration-back-to-developer-machines-3ac6c611).
- Default `bin/bundler-audit` refreshes its advisory database before scanning and requires network access;
  update failures are fatal. `bin/bundler-audit check --no-update` is an explicit cached/offline scan, not the CI gate.
- Use `git --no-pager` for agent-read Git output such as diff, show, log, and status details.
- When adding non-production/tooling files or patterns to `.dockerignore` that do not affect app runtime or CI test execution, keep `.github/workflows/ci.yml` `paths-ignore` synchronized so CI and Docker image builds are not needlessly triggered.
- Dockerfile validation uses `just lint-docker` locally and the `docker_validate` CI job. Keep the action ref current; use `just show_dockerignore` to inspect the real Docker build context.
- Keep README files and overview documentation focused on purpose, big-picture design, major flows, and non-obvious operational constraints. Keep agent instructions focused on durable decision rules and constraints. Treat code and configuration as the source of truth for implementation details; link their canonical location instead of duplicating prompts, settings, inventories, or discoverable control-flow details. Include concrete details only when needed to use, diagnose, or recover the system or explain a compatibility boundary.
- Keep the owning documentation synchronized when code changes alter architecture, workflow loading, trigger discovery, scheduling, validation contracts, env behavior, HTTP policy, or repo layout. Update agent instructions when the required agent decisions or workflow change.
- Keep engine documentation and instructions independent of any user's workflow catalog.
  `AGENTS.md`, `README.md`, and `docs/` describe framework/client contracts and general principles;
  examples use fictional workflows and placeholder configuration. Store concrete workflow
  behavior, workflow-owned provider response contracts, retry budgets, deployment/recovery notes, verification
  results, and backlog in that workflow's directory. Never promote a workflow-specific rule
  into an engine-wide policy; move misplaced notes to their owner when touching them.

## Rails Code Context

- `rails-ai-context` is a development-only gem; configuration lives in `.rails-ai-context.yml`.
- For structured schema/model context or method definitions and callers, use
  `./dockerized.sh bundle exec rails-ai-context tool <name> --no-boot`. Discover tools with `tool --list --no-boot`
  and parameters with `tool <name> --help`. Prefer `rg` for simple text searches.
- When a task needs context across Rails files, inspect the available tools and choose the
  smallest relevant set. Built-in tools are available unless `skip_tools` disables them;
  using another tool does not require a new YAML entry.
- Extend `.rails-ai-context.yml` when a task demonstrates missing relevant paths or filtered
  context that a documented option can address. Check the installed version's configuration
  docs, keep one-off filters in command arguments, and verify the change with the same focused
  query before and after. Retain project-wide settings only for recurring project needs.
- Custom tools are application code, not YAML entries: establish a recurring gap in built-in
  tools first, then follow the normal implementation/review workflow. Enable SQL or log tools
  only when those data are needed for the current task and access is already authorized.
- Static output describes source, not live database state or runtime behavior. Read the response
  for errors and incomplete sections even when the command exits successfully.
- `job_pattern` does not discover workflow packs. Use the R3x workflow skill and the existing
  workflow CLI for catalog/runtime questions. Static route discovery can misread the headless
  route reset in `config/application.rb`; inspect `config/routes.rb` directly in that case.
- Keep context generation disabled so the tool does not write agent instructions. Its generated
  setup/test suggestions do not replace this project's commands or validation policy.

## Linting Contracts

- When fixing a bug or enforcing a rule, consider whether an existing cop/check can prevent recurrence. Inspect its active configuration and tests before adding another control; prefer extending an existing cop when it owns the same contract.
- Automate unambiguous, repeatable checks with actionable messages and tests for both violations and legitimate exceptions. Do not add a cop for every preference, change production APIs to satisfy tooling, or treat lint as proof of runtime semantics.
- Prefer ordinary RuboCop AST cops for patterns visible in one file. Rubydex provides a project-wide index for relationships such as inheritance, mixins, and constant references across files; consider RuboCop's Rubydex integration only when a concrete rule needs those relationships. The installed gem alone does not prove that a cop uses the index. Do not add a separate `rdx lint` gate without a demonstrated gap. See [Rubydex structural checks](https://railsatscale.com/2026-09-08-introducing-rubydex-linter-structural-checks-for-ruby-projects/).
- Engine code and user workflow packs have separate linting contracts. `workflows/**/*` is deliberately excluded from the engine configuration; a future workflow profile should select its own looser rules, sharing cop implementations only where the contracts agree.
- `R3x/PreferR3xEnv` checks literal `R3X_*` reads in `app/` and `lib/`, plus provider/dynamic keys in integration clients. `R3x/TopLevelGoogleConstants` checks the external `Google::Apis`, `Google::Auth`, and `Google::Cloud` namespaces in clients; bare/other Google references still need review. `R3x/NoRequireAutoloadedFile` checks literal require targets from `app/` and `lib/` against configured autoload roots; keep its roots/ignored paths aligned with Rails configuration. Dynamic paths and bootstrap require calls still need review; document narrow exemptions at the call site.

## Project Shape

- Framework/runtime code lives in the app and `lib/r3x/`; user workflow packs live under `workflows/`.
- Workflows subclass `R3x::Workflow::Base`, declare triggers through the DSL, and implement `#run`.
- Workflow classes are real `ApplicationJob`s so workflow code can use `ActiveJob::Continuable` and `step` on the actual job instance.
- Solid Queue is the Active Job backend. App, queue, and cache tables currently share the primary Active Record connection in development and production; queue inserts can participate in app transactions. Revisit transactional assumptions if Solid Queue/Cache moves to another DB or backend.
- Production DB config is env-driven: prefer `R3X_DATABASE_URL`, fall back to `R3X_DATABASE_PATH`.
- Secrets are ENV-only. Do not rely on Rails encrypted credentials or `RAILS_MASTER_KEY`; provide `SECRET_KEY_BASE` and integration secrets through env/Vault.
- Vault env bootstrap supports `R3X_VAULT_TOKEN` or Kubernetes auth via `R3X_VAULT_AUTH_METHOD=kubernetes` and `R3X_VAULT_KUBERNETES_ROLE`. Invalid configured Vault auth should fail fast at boot.

## Runtime Profiles

- `bin/jobs-worker` and `bin/jobs-scheduler` set `R3X_RUNTIME_PROFILE=jobs`; this headless profile skips routes/web gems/helpers and ignores `lib/r3x/workflow/cli.rb`.
- `bin/workflow` sets `R3X_RUNTIME_PROFILE=workflow_cli`; it is headless but keeps `lib/r3x/workflow/cli.rb`.
- `bin/web` is the explicit web-only entrypoint. It disables Solid Queue in Puma and does not load workflow packs.
- These profiles are command-owned internals, not deployment knobs.
- Prefer separate web, worker, and scheduler processes in production. Plain `bin/rails server` defaults to the combined process, which loads workflow packs and owns Solid Queue scheduling. Use `bin/web` for an explicit web-only process; do not run a separate jobs scheduler with the combined process.

## Dashboard

- The default local UI is the server-rendered dashboard at `/`; Flightdeck (Solid Queue dashboard) remains at `/ops/jobs`.
- Dashboard pages are DB-first and reconstructed from persisted Solid Queue recurring-task/job rows. Workflows with no persisted runtime artifacts are invisible by design.
- Let dashboard database errors propagate to Rails error handling. Do not turn failed queries or a missing database/schema into empty collections; empty states require successful queries.
- Overview and history share `Dashboard::Run.recent_ids`: filter and limit logical runs in SQL, then load their fragments. Preserve whole-run status precedence and order by the latest fragment's activity; break equal creation/activity timestamps with the job ID.
- Activity counters aggregate in SQL with the same logical run key as history. Recent activity counts any matching fragment in the requested time window; it is independent of the history limit.
- Dashboard queue boundaries are `Dashboard::Run`, `Dashboard::RecurringTask`, and `Dashboard::DirectWorkflowEnqueuer`.
- Web-only pods do not load workflow packs. `POST /workflows/:workflow_key/runs` persists an admission request through `Dashboard::DirectWorkflowEnqueuer`; workers enqueue the real workflow through Active Job so its callbacks and concurrency limits apply. Keep request state visible separately from workflow results: successful admission does not mean successful execution.
- Logs are optional and read-only. `R3X_LOGS_PROVIDER=victorialogs` reads `R3X_VICTORIA_LOGS_URL`; missing config or query failures must not break main pages.
- Dashboard authentication is deployment-owned. Keep the web surface private or behind an authentication proxy; do not add an application user/auth system unless that product boundary changes explicitly.
- `R3X_LOG_FORMAT=json` emits structured logs with explicit levels for dashboard log views; `plain` is standard Rails text. Unsupported values raise on boot. Do not infer levels from message regexes.

## Code Map

- `lib/r3x/`: workflow DSL, triggers, loading/registry, execution context, recurring tasks, validators, gem loading.
- `app/lib/r3x/client/`: reusable outbound clients (such as HTTP and MCP) and provider integrations.
  Keep shared protocol code here; provider clients own env/auth configuration and workflow packs own tool-specific payloads.
- `app/lib/r3x/dashboard/`: dashboard query/composition objects and log provider code.
- `app/models/dashboard/`: dashboard-facing models over Solid Queue metadata.
- `app/controllers/r3x/`, `app/views/r3x/dashboard/`, `app/views/layouts/r3x/dashboard.html.erb`: dashboard and HTML surfaces in the API app.
- `app/jobs/r3x/`, `app/models/r3x/`: runtime support jobs/models.
- `workflows/`: user workflow packs. Do not write tests for workflows under this folder.
- `test/fixtures/workflows/`: fixture workflows for framework tests.
- Third-party Google constants must be referenced as `::Google`; `R3x::Client::Google` is a project namespace.
- Google Sheets `read_rows` returns raw arrays by default. Use `as_hashes: true` for row hashes;
  reject blank/duplicate headers or data beyond the header width instead of renaming columns.

## Workflow Runtime

- Workflow packs are loaded explicitly by process entrypoints, not globally during Rails boot.
- `R3x::Workflow::PackLoader` discovers `workflow.rb` files from `R3X_WORKFLOW_PATHS`, skips top-of-file `# r3x:disable ...`, and registers classes in `R3x::Workflow::Registry`.
- `PackLoader.load!(rebuild_registry: true)` rebuilds registry state but still uses Ruby `require`; it is not same-process source reload.
- Catalog-dependent entrypoints (`bin/jobs*`, `bin/workflow`, and default or combined Puma) require `R3X_WORKFLOW_PATHS` to resolve to existing directories with at least one `workflow.rb`; fail before scheduling so a broken or empty mount cannot sweep persisted tasks. An explicit web-only process has no catalog dependency.
- `R3x::RecurringTasksConfig.schedule_all!` persists schedulable triggers as Solid Queue dynamic recurring tasks and sweeps stale ones. Trigger file names, constants, and supported types must stay aligned with `lib/r3x/triggers/*.rb`.
- Scheduling entrypoints require a prepared database and propagate recurring-task synchronization errors. Database preparation belongs to `bin/setup`, `bin/rails db:prepare`, or the Docker entrypoint; do not silently skip scheduling when the database or queue tables are missing.
- Already queued jobs persist concrete workflow class names. Renaming/removing a workflow can strand old queued jobs; clean up pending jobs/tasks or accept deserialization failures.
- Workflow code can use `ctx.durable_set(name = :default, ttl: 90.days)` for best-effort dedup. Keep `ttl:` at or below `config/cache.yml` `store_options.max_age` when using `:solid_cache_store`.

## Workflow Work

- If changing workflows or framework code that affects workflow contracts, read the [R3x workflow skill](.agents/skills/r3x-workflows/SKILL.md) first and follow its task-specific reference routing.
- For resumable workflows, preserve run input, ordering, and required intermediate results independently
  of TTL cache. Continuable saves steps/cursors, not arbitrary variables or block results. Use explicit
  job serialization for small JSON-compatible snapshots, or a durable run record for larger state.
  Never apply saved indices to freshly fetched input. Review old queued payloads and manually simulate
  resume after source changes and cache eviction; see [state and delivery](.agents/skills/r3x-workflows/references/state-and-delivery.md#stable-input-across-resumptions).
- Write completion markers only after all required work succeeds. Keep temporary processing
  reservations separate; a busy item must remain unfinished and retry later. Cache reservations are
  best-effort, and deleting one without ownership checks can delete a newer attempt's reservation.
  See [completion markers and reservations](.agents/skills/r3x-workflows/references/state-and-delivery.md#completion-markers-and-processing-reservations).
- Acquire delivery reservations after preparation/classification and recheck completion after
  acquisition, so preparation failures do not block retries behind their own reservation.
- For multiple destinations, distinguish required delivery from optional backups. Save input/content
  and isolate required delivery from acknowledgment. Optional integration errors may be logged locally
  without blocking confirmation or retrying delivery; see [multiple deliveries](.agents/skills/r3x-workflows/references/state-and-delivery.md#pipelines-with-multiple-deliveries).
- Bound optional calls with a short total timeout. Retry transient required-delivery errors
  in the queue using client-owned exceptions and saved content; do not add explicit retries for
  authentication/configuration errors. Continuable can still resume after progress; see
  [caching and retries](.agents/skills/r3x-workflows/references/caching-and-retries.md#short-request-retries-versus-queued-recovery).
- Before repeating a side effect, establish provider idempotency or an explicit response contract
  that guarantees no required writes occurred, or reconcile the unknown outcome. The exception is
  when the user has explicitly accepted duplicate risk for that specific operation.
  If the decision is unclear and affects the solution, ask the user. Acceptance does not by itself
  authorize adding a new retry. Continuations and later runs can also repeat unfinished delivery;
  document the decision and boundary in the owning workflow.
- Preserve accepted classification and delivery intent across resumptions. Recomputing them must
  not convert unfinished required work into a completed skip. Validate provider success responses
  and actual delivery results before recording success; a dry-run result is not delivery.
- Use `bin/workflow list` and `bin/workflow info <key>` to inspect registered workflows.
- `bin/workflow run <path>` always requires a path to `workflow.rb`; use `--dry-run` for dry run and `--skip-cache` to bypass `with_cache`.
- New code with external side effects should default to `dry_run: true` or equivalent safe mode. Real delivery must be explicit, e.g. `dry_run: false`.
- App/runtime clients should resolve dry-run defaults through `R3x::Policy.dry_run_for(:key, dry_run)`: development/test default dry, production default real unless explicitly dry.
- Miniflux guards all write methods in the client through `R3x::Policy.dry_run_for(:miniflux)`;
  skipped writes return `false`, successful writes return `true`, and reads still call the API.
- Scratchpad scripts also default to dry run unless the user explicitly asks for real delivery.
- Keep request-level retries short because they sleep inside the worker. For multi-minute transient
  outages, disable client retries for that workflow and use bounded Active Job `retry_on` backoff so
  Solid Queue schedules the next attempt.
- The LLM client inherits RubyLLM's retry settings. Only `max_retries:` is exposed locally;
  use `max_retries: 0` with queued workflow retries. Do not duplicate SDK interval/backoff defaults.
- Wrap paid, rate-limited, or expensive external fetches in `with_cache(key:, ttl:)` to reduce
  repeated calls across retries and resumes. TTL caching is best-effort: concurrent misses or cache
  eviction can recompute, so use provider idempotency or durable database claims when duplicate
  calls are unacceptable. Keep `ttl:` at or below `config/cache.yml` `store_options.max_age` when
  using `:solid_cache_store`. See [caching and retries](.agents/skills/r3x-workflows/references/caching-and-retries.md).

## Integrations

- Before using `ctx.client.sourcetap.call_tool(name, arguments: {})`, read the Sourcetap MCP API
  and select the tool name, arguments, and result fields in the workflow. The client returns the full
  MCP tool result and raises on protocol/tool errors; source sessions belong to the server.
  See `docs/environment.md` for endpoint/token configuration.
- `R3x::Client::Mcp` owns the reusable stateless HTTP/JSON MCP protocol, without provider env names
  or source payload schemas. Provider clients compose it with their endpoint, headers, and timeout.
- Put third-party API logic in a dedicated client under `app/lib/r3x/client/<provider>/...`; keep outputs thin.
- Prefer env-name references such as `api_key_env:` or `project:` over raw secrets or parsed credential hashes. Resolve secrets lazily so dry-run paths avoid credential loading.
- Lazy-load optional/heavy gems at the smallest practical boundary with `R3x::GemLoader.require(...)`; mark the gem `require: false` in `Gemfile`.
- Prefer `R3x::Workflow::LlmSchema.define` for workflow-defined structured LLM output so workflows without schemas do not load the Schematist gem.
- Generative LLM calls expose per-call `thinking_effort:` through `message`, `analyze_image`, and
  `classify`. Choose an explicit level supported by the selected model; `judge` has no effort option.
- Use `ctx.client.llm(...).judge(input, model:, questions:, with: nil)` for typed decisions. OpenAI uses its
  Decisions API and supports image attachments through `with:`. Cloudflare Clef uses
  the lazy RubyLLM System One adapter; set provider-specific options in the LLM configuration block
  and select credentials with `<PROVIDER>_API_KEY` or `<PROVIDER>_API_TOKEN`, optionally suffixed;
  see [integrations and LLMs](.agents/skills/r3x-workflows/references/integrations-and-llm.md#typed-decisions).
  Judgment calls share LLM retries/errors and make real model requests in every environment.

## HTTP & JSON

- Prefer `httpx` for outbound HTTP in `R3x::Client` code. Do not add direct Faraday usage; existing Faraday is transitive.
- For small integration clients, build the `httpx` client inside the class. Do not inject raw HTTP connections unless the production design needs that abstraction.
- Do not use `HTTPX.with({})`; call `HTTPX.get/post/...` directly when there are no shared options. When a client needs shared options such as authentication headers, create `@connection = HTTPX.with(...)` in `initialize` and expose it with a private `attr_reader :connection`.
- For repeated workflow HTTP calls in one controlled scope, use `ctx.client.persistent_http(...) { |http| ... }`; keep persistence opt-in for measured hot paths.
- `R3x::Client::Http` follows redirects in ordinary and persistent sessions using HTTPX defaults: at most three hops, no HTTPS-to-HTTP downgrade, and no forwarding `Authorization` to another origin.
- Use `json:` for JSON request bodies and `response.json` for JSON responses. Prefer `MultiJSON` elsewhere.
- Default to JSON Schema when validating payload structure at API, LLM output, or persistence
  boundaries. Reuse the contract's schema if one exists. Otherwise, generate it from the types or
  metadata that define the contract, or write a schema if those are unavailable. Validate locally
  with `json_schemer`. Derive provider-specific constraints from the base schema. Keep rules that
  depend on application state in Ruby. In LLM prompts, describe field semantics and evidence
  requirements. When replacing a validator, check malformed payloads and representative valid
  payloads from existing producers or storage.
- Call `.raise_for_status` when a client should fail fast on transport 4xx/5xx. Do not hand-roll ordinary 2xx checks in thin clients.
- Manual provider-level error translation is fine after successful transport status, e.g. a `200` response with an error field.

## Database & SQL

- Raw SQL must support both SQLite and PostgreSQL unless explicitly adapter-branched.
- Do not write DB-specific SQL strings directly without an adapter branch and a clear unsupported-adapter error.
- Prefer DB-side filtering, deduplication, ranking, aggregation, and `UNION` over loading many rows and shaping them in Ruby.
- Tests use SQLite by default. Set `R3X_TEST_DATABASE_URL` to exercise PostgreSQL; `just test-postgres` provides the local acceptance path, and CI runs both adapters.
- Keep the Compose and CI test services on PostgreSQL 18 with the same image digest. Treat a PostgreSQL major upgrade as a separate decision.

## Env

- Required env: `R3x::Env.fetch!("KEY")`. Optional env: `R3x::Env.fetch("KEY")`.
- Do not use direct `ENV[...]` patterns that let blank strings through.
- When adding an unprefixed R3x flag, check whether it belongs in [PreferR3xEnv's `CONFIG_KEYS`](.rubocop/cop/r3x/prefer_r3x_env.rb).
- Keep `docs/environment.md` synchronized when adding, renaming, or removing env vars.
- Clients with env-name overrides should expose provider-level defaults and validate variants with underscore-suffixed prefixes, e.g. `R3x::Env.secure_fetch(api_key_env, prefix: "#{DEFAULT_API_KEY_ENV}_")`.
- For dry-run deliveries, validate caller-supplied env names in the constructor with `R3x::Env.validated_key` and fetch their values on the real delivery path. For a client that needs eager lookup, disable `R3x/NoSecureFetchInInitialize` on the constructor line and explain why.

## Naming, Zeitwerk, Autoloading

- Do not repeat namespace names in class names: `R3x::Client::Http`, not `R3x::Client::HttpClient`.
- Follow Zeitwerk path-to-constant mapping exactly. Files, directories, namespaces, and acronyms must align.
- Do not `require` or `require_relative` files from Rails autoload paths. Just reference the constant. Require only external gems/components that do not auto-require.
- One class per file. Extract nested classes to files under the parent namespace.

## Object Design

- Prefer capability-based APIs over branching on symbolic types when behavior can live on the object.
- Framework code should avoid hardcoding concrete subtypes. Prefer polymorphism, explicit capability predicates, and object-owned methods.
- Name methods around behavior, not subtype names, unless exact subtype identity is the real contract.
- Use instance variables only for state needed across methods or object lifetime. Use locals or small helpers for one-method derived values.
- When a constructor argument is used only to build another object, keep the argument local and store only the built object. For example, use an API token to build `@connection`; do not store `@api_token` solely for a later `connection` method.
- Build cheap objects in `initialize` when doing so performs no I/O and changes no external state. Use memoized lazy initialization (`@object ||= ...`) only when construction is expensive, performs I/O, or the object may never be needed.
- When multiple classes share a capability, extract a small concern with explicit predicates/required methods.
- Keep production APIs small. Do not add methods, wrappers, adapters, keyword seams, or dependency injection just because they may help a test.

## Testing

- Framework tests for workflow DSL/runtime must use generic workflow names or fixtures from `test/fixtures/workflows/`; do not hardcode real `workflows/` classes.
- Do NOT write tests for user workflow packs under `workflows/` unless explicitly required. For now, test workflows manually after writing them.
- Bug fixes should follow red/green: write a failing regression test, verify it fails, fix, verify it passes.
- Use Minitest, fixtures, semantic assertions, and the repo's RuboCop/Minitest conventions.
- Prefer `assert_predicate`, `assert_empty`, `assert_includes`, `assert_nil`, etc. over generic boolean/equality assertions.
- Keep `assert_raises` blocks around only the exact expression expected to raise.

### Stubbing and Mocking

- Use Mocha for method-level stubbing. It auto-cleans stubs and avoids manual restore boilerplate.
- `require "mocha/minitest"` must come after `require "rails/test_help"` in `test_helper.rb`.
- Prefer `stubs`; use `expects` only when the call itself is the side effect being verified.
- Do not change production APIs just to make tests easier. Test at the nearest owned boundary with Mocha, WebMock, fixtures, or plain Ruby fakes.
- `R3x/NoManualMethodPatchingInTests` forbids global method patching in tests: no constant-level `define_singleton_method`, `singleton_class.define_method`, `alias_method`, `remove_method`, or restore-by-hand patterns. Use Mocha for class/global stubs and plain fake classes/objects for stateful collaborators.
- Do not stub what you do not own via Mocha. Use WebMock for HTTP; keep Active Record queries and Solid Queue state real when practical.
- Complex stateful fakes should be plain Ruby objects/classes, not chains of Mocha expectations.
- If removing the real implementation under a stub would not break the test, the stub covers too much.

## Logging

- Use `R3x::Concerns::Logger` for class/instance logging and class-name tags. Do not hardcode class names in log strings.
- Preserve workflow/job correlation tags: `r3x.run_active_job_id`, and where useful `r3x.workflow_key` / `r3x.trigger_key`. Update dashboard log queries/docs if renaming them.
- Use block form for debug logs: `logger.debug { "..." }`.
- Use string form for info/warn/error logs: `logger.info "..."`.

## Validators

- Put shared validation logic in `lib/r3x/validators/`.
- Validators used with `validates_with` inherit from `ActiveModel::Validator` and implement `validate(record)`; they may expose `validate!` for direct use.
- Workflow DSL objects must go through the shared DSL validation layer and raise `R3x::ConfigurationError` with collected validation errors.
- Capability concerns should include their validations so individual triggers do not repeat them.

## Control Flow

- `case` dispatch on config/env/modes must list supported values or raise in `else`.
- Fail fast for unknown env prefixes, provider names, modes, trigger types, and other closed sets.

## CLI Scripts

- Use Thor for all `bin/` CLIs; do not use raw OptionParser.
- Each command is a method with `desc` and `option`.
- Set `def self.exit_on_failure? = true` and a `namespace`.
- Avoid Thor reserved method names (`run`, `invoke`, `shell`, `options`, `behavior`, `root`, `action`, `create_file`, `inside`, `run_ruby_script`). Use `map "run" => :execute` if the command must be named `run`.
- Thor `-h/--help` does not work on subcommands with required options; use `bin/tool help <command>`.

## Ruby & Rails Style

- Prefer the smallest Ruby/Rails primitive that expresses the real contract: `Hash`, `Mutex`, constants, `Data.define`, Rails helpers, models, scopes, and concerns before new abstractions/gems.
- Avoid over-engineering for hypothetical future requirements. Each class/method should have one clear reason to change.
- Keep registries idempotent and process-wide caches keyed by the real domain key. Protect concurrent writes with `Mutex`; freeze cached values when callers should not mutate them.
- Do not use `Thread.current`, `thread_mattr`, or `Current` for shared configuration, provider registries, or process caches. Use them only for intentional thread/request scope.
- Avoid `cattr_accessor`/`mattr_accessor` for mutable global state unless Rails-owned configuration behavior is specifically desired.
- For immutable value objects, prefer class-form `Data.define` and put constants inside the class body.
- For singleton-method namespace modules, use `extend self` only when the module is not meant to be included.
- Before implementing or presenting Ruby changes, look for existing stdlib, Rails, or installed gem methods that express the required behavior, including formatting and conversions. Prefer them when they make the code clearer and match the contract; check units, precision, localization, ordering, meaningful `nil`/`false` values, and failure behavior. Share repeated defaults where appropriate; avoid line-count-only changes and unrelated rewrites.
- For required and optional hash fields, follow the [hash access contracts](.agents/skills/ruby-refactor/SKILL.md#hash-access-contracts).
- For conditional hash keys, build a base hash, assign optional keys, and return it. Avoid `Hash#tap`/`merge` for simple conditional key assignment.
- Method chaining is fine when it makes data flow clearer; introduce locals when the intermediate value is reused or has important meaning.
- Prefer one-line `tap { it... }` for a single obvious post-construction tweak on the returned object. Use a named block parameter or multiline block when the object role is not obvious, there is more than one mutation, or the block contains branching/side effects that deserve a name.
- Do not remove existing code comments without explicit user approval.

## Ruby Version Updates

- `Dockerfile ARG RUBY_VERSION` owns the Ruby version; the CI setup action reads it for runner-native jobs.
- Keep both DHI image digests aligned with the version. The Renovate Ruby workflow updates them when the version changes.
- Ruby patch and minor updates can automerge when CI passes on the revision with both DHI digests aligned. Keep major upgrades manual.
- When bumping Ruby, update the Dockerfile version and both digests together and rebuild the Docker `production` target.

## Scope

- Apply these defaults to new work and touched code.
- Do not rewrite existing code only to satisfy preferences unless the task calls for that refactor.
- Track future ideas and design debt in Linear; update the existing issue when picking up an item.
  Add the `r3x` label when creating or updating project issues so they can be filtered consistently.

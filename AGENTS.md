# Instructions

This is a Rails API app for the `r3x` Ruby-native workflow engine. Keep production code simple and DHH/Sandi-friendly; tests and tooling validate that design and must not force extra production seams.

Do not add backward-compatibility layers, version markers, migration branches, or
fallbacks for old jobs or formats unless explicitly required. Prefer a controlled
rollout, such as finishing in-flight work before deployment; incompatible old state
should fail visibly rather than be silently converted or reconstructed. Identify
affected state and the rollout boundary. Do not cancel jobs without authorization.

Before adding a mode that handles the same input differently, check
current callers, documented behavior, and relevant configuration.
Keep a separate mode only if you can name a caller or documented
requirement that still needs it. If one shared behavior would change
a supported case, show the result for the same input before and after.
Ask the user for a decision if they have not already made it.

## North Star

R3x exists to make Ruby workflow packs simple to write, review, and maintain as
plain, Git-versioned domain code.

When choices compete, favor keeping workflow packs thin and easy to maintain:
absorb recurring operational mechanics (durability, retries, concurrency,
resumability, dry-run safety, scheduling) into small, standard engine
primitives rather than repeating them in packs. Keep pack-owned domain rules
and provider response contracts in the owning pack, keep `R3x::Client`
integrations stateless, and avoid adding parallel runtimes or extra services.
See [Project Principles](README.md#project-principles),
[R3x workflows](.agents/skills/r3x-workflows/SKILL.md), and
[Ruby and Rails](.agents/skills/r3x-ruby/SKILL.md) for the supporting rules.

## Agent Workflow

- Run local agent commands through an existing `just` recipe or `./dockerized.sh COMMAND [ARG...]`. Direct runner invocations preserve the caller's directory inside this checkout; `just` recipes run at the project root. Run Rails and workflow commands from the root so `.env` and relative catalog paths resolve consistently.
- Use `just setup` for an unprepared checkout, after changing the development image, or after deleting caches. See [Development](README.md#development) for setup details. Reuse the prepared environment for routine tasks. Ordinary tasks must not build images, pull service images, or fall back to host tools. dprint owns its plugin cache and may download a missing plugin; do not add a custom downloader.
- Bundler-backed development commands automatically install missing locked gems in the project bundle. Keep the lockfile frozen during ordinary commands; dependency updates remain explicit. Let installation failures stop the command. Production uses gems prepared during image builds and must not auto-install at startup. Standalone commands must not require application gems.
- Docker must run rootless or rootful without user namespace remapping. Use `./dockerized.sh compose ...` for explicit service administration. Do not source the runner or add project wrappers to `PATH`.
- CI runners use native `bin/` commands for Ruby checks. Use the official dprint action for YAML formatting in CI with the version declared in the Dockerfile. Follow [Development](README.md#development) for explicit dependency updates and user-facing local command examples.

- Do not commit, push, open PRs, or merge unless the user explicitly asks.
- Submit every change to `main` through a pull request. Push a topic branch and
  merge only after the required GitHub checks pass.
- During implementation and user-review iterations, do not automatically rerun validation after every edit. Run only focused checks when they are needed to develop or diagnose the change, such as a bug fix's red/green regression test. Do not run `just ci`, `bin/ci`, or another full-suite validation unless the user explicitly asks; present the changes for review first.
- Treat the user's request to commit the reviewed changes as approval and as the signal for full validation. Invoke the requested commit and let the pre-commit hook run `just ci` before the commit is created. Do not run `just ci` manually immediately before `git commit`, because that duplicates the hook; run it manually only when the hook is disabled or the user explicitly asks.
- If the pre-commit validation fails, fix validation-only issues and retry the commit until it passes unless the user accepts the known failure. Return changes that alter behavior or scope for user review before retrying the full validation gate.
- The pre-commit hook intentionally runs the full local `just ci` suite across the Ruby and JavaScript containers while it remains reasonably fast. Do not narrow this hook to targeted lint or tests without an explicit project decision.
- Default `bin/bundler-audit` refreshes its advisory database before scanning and requires network access;
  update failures are fatal. `bin/bundler-audit check --no-update` is an explicit cached/offline scan, not the CI gate.
- Use `git --no-pager` for agent-read Git output such as diff, show, log, and status details.
- Dockerfile validation uses `just lint-docker` locally and the `docker_validate` CI job. Keep the action ref current; use `just show_dockerignore` to inspect the real Docker build context.
- Keep README files focused on purpose, big-picture design, major flows, and non-obvious operational constraints, and keep agent instructions focused on durable decision rules. Treat code and config as the source of truth for implementation details; link canonical locations instead of duplicating discoverable inventories. Keep owning docs synchronized when architecture, workflow loading, triggers, scheduling, validation, env, HTTP policy, or repo layout change.
- Keep engine documentation and instructions independent of any user's workflow catalog.
  `AGENTS.md`, `README.md`, and `docs/` describe framework/client contracts and general principles;
  examples use fictional workflows and placeholder configuration. Store concrete workflow
  behavior, workflow-owned provider response contracts, retry budgets, deployment/recovery notes, verification
  results, and backlog in that workflow's directory. Never promote a workflow-specific rule
  into an engine-wide policy; move misplaced notes to their owner when touching them.

## Task-Specific References

Before starting or editing work in any area below, read the matching skill first. Do not rely on implicit skill activation for root-started or mixed tasks.

| When your task involves | Read before starting |
| --- | --- |
| Workflow packs, triggers, scheduling, resumable state, caching, retries, deliveries, local runs (`bin/workflow`), scratchpad scripts, MCP/Sourcetap, Sheets, or LLMs | [R3x workflows](.agents/skills/r3x-workflows/SKILL.md) |
| Engine Ruby/Rails code (`app/`, `lib/`, `bin/`), Zeitwerk, logging, validators, Thor CLIs, `R3x::GemLoader`, outbound HTTP (`httpx`), or JSON/JSON Schema (`json_schemer`) | [Ruby and Rails](.agents/skills/r3x-ruby/SKILL.md) |
| Engine tests, fixtures, Mocha/WebMock stubs, RuboCop cops, or linting contracts | [Testing and linting](.agents/skills/r3x-testing/SKILL.md) |
| Dashboard UI, run history, activity counts, logs, or workflow admission | [R3x dashboard](.agents/skills/r3x-dashboard/SKILL.md) |
| Process entrypoints, runtime profiles, raw SQL, PostgreSQL services, or Dockerfile/Ruby version updates | [R3x runtime](.agents/skills/r3x-runtime/SKILL.md) |
| Structured schema/model/caller queries across Rails files with `rails-ai-context` or editing `.rails-ai-context.yml` (prefer `rg` for simple text searches) | [Rails code context](.agents/skills/r3x-rails-context/SKILL.md) |

Early-gate reminders (full rules live in the skills above):
- Default new code with external side effects and scratchpad scripts to dry run; real delivery must be explicit.
- Do not remove existing code comments without explicit user approval.

## Project Shape

- Framework/runtime code lives in the app and `lib/r3x/`; user workflow packs live under `workflows/`.
- Workflows subclass `R3x::Workflow::Base`, declare triggers through the DSL, and implement `#run`.
- Workflow classes are real `ApplicationJob`s so workflow code can use `ActiveJob::Continuable` and `step` on the actual job instance.
- GoodJob is the Active Job backend. App, queue, and cache tables currently share the primary Active Record connection in development and production; queue inserts can participate in app transactions. Revisit transactional assumptions if GoodJob or Solid Cache moves to another DB or backend.
- PostgreSQL is the database in every environment. Production requires `R3X_DATABASE_URL`.
- Secrets are ENV-only. Do not rely on Rails encrypted credentials or `RAILS_MASTER_KEY`; provide `SECRET_KEY_BASE` and integration secrets through env/Vault.
- Vault env bootstrap supports `R3X_VAULT_TOKEN` or Kubernetes auth via `R3X_VAULT_AUTH_METHOD=kubernetes` and `R3X_VAULT_KUBERNETES_ROLE`. Invalid configured Vault auth should fail fast at boot.

## Code Map

- `lib/r3x/`: workflow DSL, triggers, loading/registry, execution context, recurring tasks, validators, gem loading.
- `app/lib/r3x/client/`: reusable outbound clients (such as HTTP and MCP) and provider integrations.
  Keep shared protocol code here; provider clients own env/auth configuration and workflow packs own tool-specific payloads.
- `app/lib/r3x/dashboard/`: dashboard query/composition objects and log provider code.
- `app/models/dashboard/`: dashboard-facing models over GoodJob metadata.
- `app/controllers/r3x/`, `app/views/r3x/dashboard/`, `app/views/layouts/r3x/dashboard.html.erb`: dashboard and HTML surfaces in the API app.
- `app/jobs/r3x/`: runtime support jobs.
- `workflows/`: user workflow packs. Follow the [workflow verification rules](.agents/skills/r3x-workflows/SKILL.md#preserve-these-boundaries).
- `test/fixtures/workflows/`: fixture workflows for framework tests.
- Third-party Google constants must be referenced as `::Google`; `R3x::Client::Google` is a project namespace.

## Env

- Required env: `R3x::Env.fetch!("KEY")`. Optional env: `R3x::Env.fetch("KEY")`.
- Do not use direct `ENV[...]` patterns that let blank strings through.
- When adding an unprefixed R3x flag, check whether it belongs in [PreferR3xEnv's `CONFIG_KEYS`](.rubocop/cop/r3x/prefer_r3x_env.rb).
- Keep `docs/environment.md` synchronized when adding, renaming, or removing env vars.
- Clients with env-name overrides should expose provider-level defaults and validate variants with underscore-suffixed prefixes, e.g. `R3x::Env.secure_fetch(api_key_env, prefix: "#{DEFAULT_API_KEY_ENV}_")`.
- For dry-run deliveries, validate caller-supplied env names in the constructor with `R3x::Env.validated_key` and fetch their values on the real delivery path. For a client that needs eager lookup, disable `R3x/NoSecureFetchInInitialize` on the constructor line and explain why.

## Scope

- Apply these defaults to new work and touched code.
- Do not rewrite existing code only to satisfy preferences unless the task calls for that refactor.
- Track future ideas and design debt in Linear; update the existing issue when picking up an item.
  Add the `r3x` label when creating or updating project issues so they can be filtered consistently.

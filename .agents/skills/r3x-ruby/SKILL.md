---
name: r3x-ruby
description: Project-specific Ruby, Rails, client, HTTP/JSON, gem-loading, logging, validator, and Thor CLI conventions for the R3x engine (app/, lib/, bin/). Mandatory baseline over general Ruby/Rails style skills; do not use for user workflow packs alone.
---

# Ruby and Rails

Read before adding or changing engine Ruby/Rails code, clients, gems, logging, validators, control flow, or interactive `bin/` CLIs.
This project-specific skill takes precedence over general Ruby or Rails style skills; apply those where compatible.

## Naming, Zeitwerk, Autoloading

- Do not repeat namespace names in class names: use `R3x::Client::Http` rather than naming the class `HttpClient`.
- Follow Zeitwerk path-to-constant mapping exactly. Files, directories, namespaces, and acronyms must align.
- Do not `require` or `require_relative` files from Rails autoload paths; reference the constant instead. Require only external gems/components that do not auto-require.
- One class per file. Extract nested classes to files under the parent namespace.

## Object Design

- Prefer capability-based APIs, polymorphism, and explicit capability predicates over branching on symbolic subtypes. Extract shared capabilities into small concerns with explicit predicates/required methods.
- Keep constructor arguments used only to build another object local and store only the built object (e.g. build `@connection` from an API token instead of storing `@api_token`).
- Build cheap objects in `initialize` when doing so performs no I/O and changes no external state. Use memoized lazy initialization (`@object ||= ...`) only when construction is expensive, performs I/O, or the object may never be needed.
- Keep production APIs small. Do not add methods, wrappers, adapters, keyword seams, or dependency injection solely to help tests.

## Clients, Gems, HTTP and JSON

- Put third-party API logic in `app/lib/r3x/client/<provider>.rb` (or `<provider>/...` for multi-class namespaces); keep outputs thin. `R3x::Client::Mcp` owns stateless HTTP/JSON MCP protocol without provider env names or payload schemas; provider clients compose it with endpoint, headers, and timeout.
- Prefer env-name references (`api_key_env:`, `project:`) over raw secrets or parsed credential hashes. Resolve secrets lazily so dry-run paths avoid credential loading, and resolve client write dry-run defaults through `R3x::Policy.dry_run_for(:key, dry_run)`.
- Lazy-load optional/heavy gems at the smallest practical boundary with `R3x::GemLoader.require(...)` and mark them `require: false` in `Gemfile`.
- Use `httpx` for outbound HTTP in `R3x::Client` code. Do not add direct Faraday usage (existing Faraday is transitive). Build the `httpx` client inside small integration clients without injecting raw HTTP connections unless production needs it.
- Do not use `HTTPX.with({})`; call `HTTPX.get/post/...` directly when there are no shared options. When a client needs shared options (e.g. auth headers), set `@connection = HTTPX.with(...)` in `initialize` and expose it via private `attr_reader :connection`.
- Preserve redirect behavior in both ordinary and persistent `R3x::Client::Http` sessions. Follow at most three hops, reject HTTPS-to-HTTP downgrades, and strip `Authorization` on redirects to another origin.
- Call `.raise_for_status` for HTTP 4xx/5xx errors. Check any provider-required success status separately because 3xx responses do not raise. Handle provider errors reported in a `200` response body.
- Use `json:` for JSON request bodies. Prefer `response.json` when it preserves the required parser behavior and options. Prefer `MultiJSON` elsewhere.
- Default to JSON Schema when validating payload structure at API, LLM output, or persistence boundaries. Reuse an existing contract schema, generate it from defining types/metadata, or write one if unavailable. Validate locally with `json_schemer`, derive provider constraints from the base schema, and keep application-state rules in Ruby. When replacing a validator, check malformed and representative valid payloads from existing producers or storage.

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

- `case` dispatch on config, env, modes, provider names, trigger types, or other closed sets must list supported values and raise in `else`.

## CLI Scripts

- Use Thor for interactive/multi-command `bin/` CLIs; do not use raw `OptionParser`.
- Define each command with `desc` and `option`, define `self.exit_on_failure?` returning `true`, and set a `namespace`.
- Avoid Thor reserved method names (`run`, `invoke`, `shell`, `options`, `behavior`, `root`, `action`, `create_file`, `inside`, `run_ruby_script`); use `map "run" => :execute` if the command must be named `run`.
- Thor `-h/--help` does not work on subcommands with required options; use `bin/tool help <command>`.

## Ruby & Rails Style

- Prefer existing stdlib, Rails, or installed gem primitives (`Hash`, `Mutex`, `Data.define`, Rails helpers/models/scopes/concerns) before adding new abstractions or gems; check units, precision, localization, ordering, meaningful `nil`/`false` values, and failure behavior.
- Keep registries idempotent and process-wide caches keyed by the real domain key. Protect concurrent writes with `Mutex`; freeze cached values when callers should not mutate them.
- Do not use `Thread.current`, `thread_mattr`, or `Current` for shared configuration, provider registries, or process caches; use them only for intentional thread/request scope.
- Avoid `cattr_accessor`/`mattr_accessor` for mutable global state unless Rails-owned configuration behavior is specifically desired.
- For immutable value objects, prefer class-form `Data.define` and put constants inside the class body.
- Use `extend self` only on singleton-method namespace modules not meant to be included.
- For required and optional hash fields, follow the [hash access contracts](../ruby-refactor/SKILL.md#hash-access-contracts).
- For conditional hash keys, build a base hash, assign optional keys, and return it; avoid `Hash#tap`/`merge` for simple conditional key assignment.
- Use one-line `tap { it... }` only for a single obvious post-construction tweak; use a named block parameter or multiline block for multiple mutations, branching, or side effects.
- Do not remove existing code comments without explicit user approval.

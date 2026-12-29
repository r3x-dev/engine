---
name: r3x-testing
description: Write or update R3x engine Minitest suites, fixtures, Mocha/WebMock stubs, or custom RuboCop cops under .rubocop/cop/r3x/. Do not use for manual verification of user workflow packs.
---

# Testing and Linting

Read before writing or updating engine tests, fixtures, stubs/mocks, RuboCop cops, or linting contracts.

## Testing

- Framework tests for workflow DSL/runtime must use generic workflow names or fixtures from `test/fixtures/workflows/`; do not hardcode real `workflows/` classes.
- For user workflow packs, follow the [workflow verification rules](../r3x-workflows/SKILL.md#preserve-these-boundaries).
- Bug fixes should follow red/green: write a failing regression test, verify it fails, fix, verify it passes.
- Use Minitest, fixtures, semantic assertions, and the repo's RuboCop/Minitest conventions.
- Prefer `assert_predicate`, `assert_empty`, `assert_includes`, `assert_nil`, etc. over generic boolean/equality assertions.
- Keep `assert_raises` blocks around only the exact expression expected to raise.
- Use the shared [`with_env` test helper](../../../test/support/test_env_helpers.rb)
  for temporary environment overrides. Wrap the code that reads the variable.
  For a client that reads env in `initialize`, wrap the constructor call. The
  helper restores prior values and unsets newly introduced keys after the block,
  including when it raises.

### Stubbing and Mocking

- Use Mocha for method-level stubbing. It auto-cleans stubs and avoids manual restore boilerplate.
- `require "mocha/minitest"` must come after `require "rails/test_help"` in `test_helper.rb`.
- Prefer `stubs`; use `expects` only when the call itself is the side effect being verified.
- Do not change production APIs just to make tests easier. Test at the nearest owned boundary with Mocha, WebMock, fixtures, or plain Ruby fakes.
- Avoid global method patching or restore-by-hand patterns in tests. `R3x/NoManualMethodPatchingInTests` enforces this for constant-level `define_singleton_method` and `singleton_class.{define_method,alias_method,remove_method}` in `test/**/*_test.rb`; use Mocha for class/global stubs and plain fake classes/objects for stateful collaborators.
- Use WebMock for HTTP; keep Active Record queries and GoodJob state real when practical. For external non-HTTP boundaries, use a narrow Mocha stub only when a real implementation or a fake at an owned boundary is impractical (for example, `HighLine.new` for interactive input).
- Complex stateful fakes should be plain Ruby objects/classes, not chains of Mocha expectations.
- If removing the real implementation under a stub would not break the test, the stub covers too much.

## Linting Contracts

- When fixing a bug or enforcing a rule, inspect existing checks, their active configuration and tests. Prefer extending a cop that already owns the contract. Before adding a custom cop, show evidence that the problem recurs.
- Automate unambiguous, repeatable checks with actionable messages and tests for violations and legitimate exceptions. Verify that suggested replacements and autocorrections preserve return values and exceptions on examples with and without optional arguments. When correctness depends on runtime context, prefer guidance in the relevant skill. Do not change production APIs to satisfy tooling or treat lint as proof of runtime behavior.
- Prefer ordinary RuboCop AST cops for patterns visible in one file. Rubydex provides a project-wide index for relationships such as inheritance, mixins, and constant references across files; consider RuboCop's Rubydex integration only when a concrete rule needs those relationships. The installed gem alone does not prove that a cop uses the index. Do not add a separate `rdx lint` gate without a demonstrated gap. See [Rubydex structural checks](https://railsatscale.com/2026-09-08-introducing-rubydex-linter-structural-checks-for-ruby-projects/).
- Engine code and user workflow packs have separate linting contracts. `workflows/**/*` is deliberately excluded from engine `.rubocop.yml`; workflow catalogs own their own looser profile, sharing cop implementations only where the contracts agree.
- Check each cop's active `Include`/`Exclude` configuration before relying on its scope. For unprefixed config flags, follow the `CONFIG_KEYS` comment in [PreferR3xEnv](../../../.rubocop/cop/r3x/prefer_r3x_env.rb). Keep pre-Rails bootstrap outside this cop's config coverage.
- `R3x/TopLevelGoogleConstants` checks the external `Google::Apis`, `Google::Auth`, and `Google::Cloud` namespaces in clients; bare/other Google references still need review. `R3x/NoRequireAutoloadedFile` checks literal require targets from `app/` and `lib/` against configured autoload roots; keep its roots/ignored paths aligned with Rails configuration. Dynamic paths and bootstrap require calls still need review; document narrow exemptions at the call site.

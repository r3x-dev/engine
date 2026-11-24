# Environment

This app is configured through environment variables. Do not document real
secret values here, in workflow docs, or in examples. Use placeholder values
that show shape only.

Boolean flags parsed by R3x accept exactly `true`, `false`, `1`, or `0`. An unset
or whitespace-only flag uses its default. Any other value raises an error when read.

## Runtime

| Name | Required | Used by | Description | Example |
| --- | --- | --- | --- | --- |
| `SECRET_KEY_BASE` | Production | Rails | Rails secret key base for production boot. | `SECRET_KEY_BASE=<generated>` |
| `RAILS_ENV` | Optional | Rails, Puma | Rails environment. Defaults depend on the command. | `RAILS_ENV=production` |
| `RAILS_LOG_LEVEL` | Optional | Production config | Rails log level. Defaults to `info` in production. | `RAILS_LOG_LEVEL=debug` |
| `RAILS_MAX_THREADS` | Optional | Puma, database config | Web and database thread sizing. | `RAILS_MAX_THREADS=5` |
| `WEB_CONCURRENCY` | Optional | Puma | Puma worker count. | `WEB_CONCURRENCY=2` |
| `PORT` | Optional | Puma | HTTP port. Defaults to `3000`. | `PORT=3000` |
| `PIDFILE` | Optional | Puma | Puma pidfile path. | `PIDFILE=tmp/pids/server.pid` |
| `CI` | Optional | Test config | Enables eager loading in test. | `CI=true` |
| `BUNDLE_GEMFILE` | Optional | Bundler boot | Gemfile path. Defaults to this repo's `Gemfile`. | `BUNDLE_GEMFILE=/app/Gemfile` |

## Database And Queue

| Name | Required | Used by | Description | Example |
| --- | --- | --- | --- | --- |
| `R3X_DATABASE_URL` | Required in production | `config/database.yml` | PostgreSQL primary database URL. | `R3X_DATABASE_URL=postgresql://<user>:<password>@db.example/r3x` |
| `R3X_TEST_DATABASE_URL` | Optional test override | `config/database.yml`, CI | PostgreSQL URL for a dedicated test database. Defaults to `r3x_test` on the Compose service. | `R3X_TEST_DATABASE_URL=postgresql://r3x:<password>@127.0.0.1:5432/r3x_test` |
| `JOB_THREADS` | Optional | Solid Queue config, database pool sizing | Worker thread count. Defaults to `3` in queue configs. | `JOB_THREADS=3` |
| `JOB_CONCURRENCY` | Optional | Solid Queue config | Worker process count in `fork` mode. Defaults to `1`. | `JOB_CONCURRENCY=1` |
| `SOLID_QUEUE_SUPERVISOR_MODE` | Optional | `bin/jobs`, `bin/jobs-worker`, `bin/jobs-scheduler` | Defaults to `fork`. Use `async` to run queue components as threads in the supervisor process. | `SOLID_QUEUE_SUPERVISOR_MODE=async` |
| `SOLID_QUEUE_SHUTDOWN_TIMEOUT_SECONDS` | Optional | Production config | Solid Queue graceful shutdown timeout. Defaults to `900`. | `SOLID_QUEUE_SHUTDOWN_TIMEOUT_SECONDS=900` |
| `SOLID_QUEUE_SUPERVISOR_MODE` | Optional | Solid Queue jobs entrypoints, Puma | Defaults to `fork`. Set to `async` to run workers, dispatchers, and the scheduler as threads in the supervisor process. | `SOLID_QUEUE_SUPERVISOR_MODE=async` |
| `SOLID_QUEUE_IN_PUMA` | Command-owned | `bin/web`, Puma, workflow entrypoint | Plain Puma defaults to combined web, Solid Queue, and workflow loading. `bin/web` sets this to `false` for the explicit web-only role; deployment charts should select the command instead of setting this directly. | `SOLID_QUEUE_IN_PUMA=false` |

Select `bin/jobs-worker` or `bin/jobs-scheduler` in the deployment. Both commands override inherited
`SOLID_QUEUE_CONFIG` with their role's queue file and set `SOLID_QUEUE_SKIP_RECURRING` to `true`
for the worker and `false` for the scheduler. Use `bin/jobs` for a custom Solid Queue configuration.

## Workflow Runtime

| Name | Required | Used by | Description | Example |
| --- | --- | --- | --- | --- |
| `R3X_WORKFLOW_PATHS` | Required for jobs, workflow list/info, and default Puma | Pack loader, `bin/jobs*`, `bin/workflow list`, `bin/workflow info` | File path list of workflow pack directories. Catalog loading fails when a configured directory is missing or the catalog contains no `workflow.rb` entrypoints. Explicit web-only Puma does not use it. Uses the platform path separator. | `R3X_WORKFLOW_PATHS=/app/workflows` |
| `R3X_RUNTIME_PROFILE` | Command-owned | `config/runtime_profile.rb`, `bin/jobs-worker`, `bin/jobs-scheduler`, `bin/workflow` | Internal headless boot profile. Entrypoints set this themselves; deployment charts should not set it directly. The web-only role is selected separately through `bin/web`. | `R3X_RUNTIME_PROFILE=jobs` |
| `R3X_TIMEZONE` | Optional | Schedule triggers, dashboard helper | Default timezone for cron triggers and dashboard timestamp display when no trigger timezone is embedded. | `R3X_TIMEZONE=Etc/UTC` |
| `R3X_SKIP_CACHE` | Optional (development environment flag) | Workflow CLI, workflow cache policy | Boolean. Bypasses all workflow caching, including `with_cache(key:, ttl:)`. Production boot rejects this environment flag. `bin/workflow run --skip-cache` remains an explicit one-run operator override in production. | `R3X_SKIP_CACHE=true` |
| `R3X_DRY_RUN` | Optional | `R3x::Policy` | Boolean. `true` enables global dry run for clients that support it; per-feature and per-call settings cannot enable real writes. `false` sets a real-write default while allowing per-feature dry run. When unset, `development` and `test` default to dry-run. CLI `--dry-run` / `--no-dry-run` overrides this global value for one run. | `R3X_DRY_RUN=true` |
| `R3X_<FEATURE>_DRY_RUN` | Optional | `R3x::Policy` | Boolean per-feature default for dry-run-aware clients. Applies when global dry run is not enabled; falls back to `R3X_DRY_RUN`, then the environment default. | `R3X_DISCORD_DRY_RUN=true` |
| `R3X_MINIFLUX_DRY_RUN` | Optional | Miniflux client writes | Boolean setting for all Miniflux writes, subject to global dry run. Dry-run skips PUT and returns `false`; reads still call the API. | `R3X_MINIFLUX_DRY_RUN=true` |
| `R3X_HEALTHCHECKS_IO_DRY_RUN` | Optional | Healthchecks.io client | Skips all Healthchecks.io requests and returns `nil`, subject to global dry run. `run` still executes its block and propagates exceptions. | `R3X_HEALTHCHECKS_IO_DRY_RUN=true` |

## Logging And Dashboard

| Name | Required | Used by | Description | Example |
| --- | --- | --- | --- | --- |
| `R3X_LOG_FORMAT` | Optional | `R3x::Log` | `json` or `plain`. Structured JSON is required for dashboard log levels and run-log correlation. | `R3X_LOG_FORMAT=json` |
| `R3X_LOGS_PROVIDER` | Optional | Dashboard logs | Enables indexed run-log queries. Current supported value is `victorialogs`. | `R3X_LOGS_PROVIDER=victorialogs` |
| `R3X_VICTORIA_LOGS_URL` | Required when VictoriaLogs client/log provider is used | `R3x::Client::VictoriaLogs`, dashboard logs | VictoriaLogs base URL. Custom names may start with this prefix. | `R3X_VICTORIA_LOGS_URL=http://victoria-logs.example:9428` |
| `R3X_VICTORIA_LOGS_URL_*` | Optional variant | `R3x::Client::VictoriaLogs` | Alternate VictoriaLogs URL env names accepted by explicit `url_env:`. | `R3X_VICTORIA_LOGS_URL_STAGING=http://victoria-logs-staging.example:9428` |

## Vault Bootstrap

| Name | Required | Used by | Description | Example |
| --- | --- | --- | --- | --- |
| `R3X_VAULT_ADDR` | Required when Vault is active | Vault client and boot initializer | Vault base URL. | `R3X_VAULT_ADDR=http://vault.example:8200` |
| `R3X_VAULT_SECRETS_PATH` | Required to load env from Vault | Vault boot initializer, diagnose command | KV v2 path loaded into `ENV` at boot. Secret payload keys must not start with `R3X_`. | `R3X_VAULT_SECRETS_PATH=secret/data/env/r3x` |
| `R3X_VAULT_TOKEN` | Required for token auth | Vault client | Vault token for token auth. | `R3X_VAULT_TOKEN=<token>` |
| `R3X_VAULT_AUTH_METHOD` | Optional | Vault config | `token` or `kubernetes`. Blank defaults to token auth. | `R3X_VAULT_AUTH_METHOD=kubernetes` |
| `R3X_VAULT_KUBERNETES_ROLE` | Required for Kubernetes auth | Vault Kubernetes auth | Vault role used for Kubernetes login. | `R3X_VAULT_KUBERNETES_ROLE=r3x` |
| `R3X_VAULT_KUBERNETES_AUTH_PATH` | Optional | Vault Kubernetes auth | Vault Kubernetes auth mount. Defaults to `auth/kubernetes`. | `R3X_VAULT_KUBERNETES_AUTH_PATH=auth/kubernetes` |
| `R3X_VAULT_KUBERNETES_TOKEN_PATH` | Optional | Vault Kubernetes auth | Service account token file path. Defaults to Kubernetes' standard token path. | `R3X_VAULT_KUBERNETES_TOKEN_PATH=/var/run/secrets/kubernetes.io/serviceaccount/token` |
| `R3X_SKIP_VAULT_ENV_LOAD` | Optional | Vault boot initializer | Boolean diagnostic escape hatch that skips Vault env loading. | `R3X_SKIP_VAULT_ENV_LOAD=true` |

## Integration Clients

| Name | Required | Used by | Description | Example |
| --- | --- | --- | --- | --- |
| `MINIFLUX_URL` | Required when Miniflux client is used | `R3x::Client::Miniflux`, `ctx.client.miniflux` | Miniflux base URL. Custom names may start with this prefix. | `MINIFLUX_URL=https://miniflux.example` |
| `MINIFLUX_URL_*` | Optional variant | Miniflux explicit `url_env:` | Alternate Miniflux URL env names. | `MINIFLUX_URL_PERSONAL=https://miniflux.example` |
| `MINIFLUX_API_KEY` | Required when Miniflux client is used | `R3x::Client::Miniflux`, `ctx.client.miniflux` | Miniflux API token. Custom names may start with this prefix. | `MINIFLUX_API_KEY=<token>` |
| `MINIFLUX_API_KEY_*` | Optional variant | Miniflux explicit `api_key_env:` | Alternate Miniflux token env names. | `MINIFLUX_API_KEY_PERSONAL=<token>` |
| `FEEDWAY_URL` | Required for real Feedway publishing | `R3x::Client::Feedway`, `ctx.client.feedway` | Feedway base URL. Custom names may start with this prefix. | `FEEDWAY_URL=http://localhost:8080` |
| `FEEDWAY_URL_*` | Optional variant | Feedway explicit `url_env:` | Alternate Feedway URL env names. | `FEEDWAY_URL_STAGING=https://feedway-staging.example` |
| `FEEDWAY_API_TOKEN` | Required for real Feedway publishing | `R3x::Client::Feedway`, `ctx.client.feedway` | Feedway API Bearer token. Custom names may start with this prefix. | `FEEDWAY_API_TOKEN=<token>` |
| `FEEDWAY_API_TOKEN_*` | Optional variant | Feedway explicit `api_token_env:` | Alternate Feedway API token env names. | `FEEDWAY_API_TOKEN_STAGING=<token>` |
| `SOURCETAP_URL` | Required when Sourcetap client is used | `R3x::Client::Sourcetap`, `ctx.client.sourcetap` | Full stateless JSON MCP endpoint, including `/mcp`. Reads still run in dry-run mode. | `SOURCETAP_URL=https://sourcetap.example/mcp` |
| `SOURCETAP_URL_*` | Optional variant | Sourcetap explicit `url_env:` | Alternate Sourcetap endpoint env names. | `SOURCETAP_URL_STAGING=https://sourcetap-staging.example/mcp` |
| `SOURCETAP_AUTH_TOKEN` | Required when Sourcetap client is used | `R3x::Client::Sourcetap`, `ctx.client.sourcetap` | MCP Bearer token; the remote server owns source sessions. | `SOURCETAP_AUTH_TOKEN=<token>` |
| `SOURCETAP_AUTH_TOKEN_*` | Optional variant | Sourcetap explicit `auth_token_env:` | Alternate Sourcetap token env names. | `SOURCETAP_AUTH_TOKEN_STAGING=<token>` |
| `PROMETHEUS_URL` | Required when Prometheus client is used | `R3x::Client::Prometheus`, `ctx.client.prometheus` | Prometheus base URL. Custom names may start with this prefix. | `PROMETHEUS_URL=http://prometheus.example:9090` |
| `PROMETHEUS_URL_*` | Optional variant | Prometheus explicit `url_env:` | Alternate Prometheus URL env names. | `PROMETHEUS_URL_HOME=http://prometheus-home.example:9090` |
| `DISCORD_BOT_TOKEN` | Required for Discord message subscriptions | Scheduler | Bot token with View Channel, Read Message History, and Message Content intent enabled. | — |
| `R3X_DISCORD_ALLOWED_AUTHOR_IDS` | Required for Discord message subscriptions | Scheduler | Comma-separated Discord user IDs allowed to trigger workflows across subscribed channels. | `123456789012345678,234567890123456789` |
| `DISCORD_WEBHOOK_URL` | Required for real Discord delivery using the default env | `R3x::Client::Discord`, `ctx.client.discord` | Discord webhook URL. Custom names may start with this prefix. | `DISCORD_WEBHOOK_URL=https://discord.com/api/webhooks/...` |
| `DISCORD_WEBHOOK_URL_*` | Optional variant | Discord explicit `webhook_url_env:` | Alternate Discord webhook env names for workflow-specific destinations. | `DISCORD_WEBHOOK_URL_NEWS=https://discord.com/api/webhooks/...` |
| `OCRSPACE_API_KEY` | Required when OCR client is used | `R3x::Client::Ocr`, `ctx.client.ocr` | OCR.space API key. Custom names may start with this prefix. | `OCRSPACE_API_KEY=<token>` |
| `OCRSPACE_API_KEY_*` | Optional variant | OCR explicit `api_key_env:` | Alternate OCR.space key env names. | `OCRSPACE_API_KEY_WORKFLOW=<token>` |
| `APIFY_API_KEY` | Required when Apify uses the default env key | `R3x::Client::Apify`, `ctx.client.apify` | Apify API token. | `APIFY_API_KEY=<token>` |
| `APIFY_API_KEY_*` | Optional variant | Apify explicit `api_key_env:` | Alternate Apify token env names. | `APIFY_API_KEY_SCRAPERS=<token>` |
| `OPENCODE_GO_API_KEY` | Required when selected as `api_key_env` for `ctx.client.llm` | `ctx.client.llm` | OpenCode Go token. Routed through RubyLLM's OpenAI-compatible adapter with the OpenCode endpoint. | `OPENCODE_GO_API_KEY=<token>` |
| `OPENCODE_GO_API_KEY_*` | Optional variant | `ctx.client.llm(api_key_env: ...)` | Alternate OpenCode Go token env names. | `OPENCODE_GO_API_KEY_PROJECTA=<token>` |
| `CLOUDFLARE_API_KEY` / `CLOUDFLARE_API_TOKEN` and underscore-suffixed variants | Required when Cloudflare judgments are selected | `ctx.client.llm(api_key_env: ...)` | Workers AI token with Read/Edit access; both naming conventions are accepted. | `CLOUDFLARE_API_TOKEN_PROJECTA=<token>` |
| `CLOUDFLARE_ACCOUNT_ID` / `CLOUDFLARE_ACCOUNT_ID_*` | When chosen by the workflow | LLM configuration block | Suggested env names for a 32-character hexadecimal account ID; the block explicitly reads the selected name and sets `config.cloudflare_account_id`. | `CLOUDFLARE_ACCOUNT_ID_PROJECTA=<account-id>` |
| `<PROVIDER>_API_KEY` / `<PROVIDER>_API_TOKEN` and underscore-suffixed variants | Required when LLM client is used | `ctx.client.llm` | Dynamic credential env names; the prefix identifies a registered provider. The exact selected name is read, without fallback between KEY and TOKEN. | `GEMINI_API_KEY_MAIN=<token>` |
| `GOOGLE_CLIENT_ID_*` | Required when Google OAuth clients are used | `R3x::Client::GoogleAuth` | OAuth client ID for the selected project suffix. | `GOOGLE_CLIENT_ID_MAIN=<client-id>` |
| `GOOGLE_CLIENT_SECRET_*` | Required when Google OAuth clients are used | `R3x::Client::GoogleAuth` | OAuth client secret for the selected project suffix. | `GOOGLE_CLIENT_SECRET_MAIN=<client-secret>` |
| `GOOGLE_REFRESH_TOKEN_*` | Required when Google OAuth clients are used | `R3x::Client::GoogleAuth`, `bin/google-oauth` | OAuth refresh token for the selected project suffix. | `GOOGLE_REFRESH_TOKEN_MAIN=<refresh-token>` |
| `HEALTHCHECKS_IO_URL` | Required for real Healthchecks.io requests using the default env key | `R3x::Client::HealthchecksIO`, `ctx.client.healthchecks_io` | Healthchecks ping endpoint base. | `HEALTHCHECKS_IO_URL=https://hc.example/ping/` |
| `HEALTHCHECKS_IO_URL_*` | Optional variant | Healthchecks.io explicit `ping_endpoint_env:` | Alternate ping endpoint base. | `HEALTHCHECKS_IO_URL_STAGING=https://hc-staging.example/ping/` |

Document workflow-owned environment variables in the affected workflow's directory. This table
covers engine and integration-client configuration, independent of the installed workflow catalog.

## Scratchpad And Local Scripts

| Name | Required | Used by | Description | Example |
| --- | --- | --- | --- | --- |
| `MARKDOWNIFY_URL` | Optional | `scratchpad/markdownify_test.rb` | URL used by the scratchpad markdownify script. | `MARKDOWNIFY_URL=https://example.com/article` |
| `MARKDOWNIFY_METHOD` | Optional | `scratchpad/markdownify_test.rb` | Markdownify method for the scratchpad script. | `MARKDOWNIFY_METHOD=auto` |
| `MARKDOWNIFY_RETAIN_IMAGES` | Optional | `scratchpad/markdownify_test.rb` | String boolean for retaining images in scratchpad output. | `MARKDOWNIFY_RETAIN_IMAGES=false` |

# Workflows

R3x loads Ruby workflow packs into its Rails application. Each pack declares its
triggers, prepares data and delivers results using the engine's integration clients.
A catalog can live in a separate repository; `R3X_WORKFLOW_PATHS` selects it.

The maintained authoring guide is the
[R3x workflow skill](../.agents/skills/r3x-workflows/SKILL.md). Its entrypoint explains
the shared rules and selects task-specific references:

- [Runtime and structure](../.agents/skills/r3x-workflows/references/runtime.md)
- [State, resumptions and delivery](../.agents/skills/r3x-workflows/references/state-and-delivery.md)
- [Caching and retries](../.agents/skills/r3x-workflows/references/caching-and-retries.md)
- [Integrations and LLMs](../.agents/skills/r3x-workflows/references/integrations-and-llm.md)
- [Local verification](../.agents/skills/r3x-workflows/references/local-verification.md)

See the [worked digest](workflows/example_multi_step_digest.md) for a composed
example and its delivery limitations. Environment and deployment setup remain in
[environment.md](environment.md) and [deployment.md](deployment.md).

## Discord messages

```ruby
trigger :discord_message, key: :posters, channel_id: "123456789012345678", attachments: :images, run_per: :message
```

When the catalog has a Discord subscription, the scheduler starts one poller
on a 60-second interval. It reads channels in sequence and shares each page
across subscriptions to that channel. A slow cycle can delay the next read.
A new subscription starts at the current end of the channel. Restarting with
the same workflow and trigger keys resumes from the saved message ID. Give a
different channel a new trigger key.

Each Discord request has a 10-second deadline. A timeout, temporary outage or
decompression error defers that channel until a later poll. The poller still
checks the HTTP status and rate limit headers if the response body fails to
decode. A rate limit pauses the affected channel. A global or unspecified
limit pauses all channels. The poller honors the longest applicable retry
delay and exhausted bucket reset. It waits 60 seconds if a 429 provides no
usable delay. These deadlines live in the poller process.
An overlapping scheduler or a restart can issue a request before a limit expires.

Invalid configuration or an unexpected polling or enqueue error makes the scheduler
exit with status 1. In a combined deployment, Puma also exits with status 1,
even if a hot or phased restart is waiting for the active poll to finish.
During graceful shutdown, the scheduler gives the active poll half of the Solid
Queue shutdown timeout to finish, then warns and interrupts it.

Choose `run_per: :message` for one run with all matching images, or
`run_per: :attachment` for a separate run per image. Each run receives
`channel_id`, `message_id`, `content` and an ordered `attachments` array in
`ctx.trigger.payload`. Each attachment carries its original Discord ID. The workflow
uses those IDs to retrieve the images. Only messages from allowed human authors
with image attachments on the message itself qualify. When per-attachment runs
share a concurrency key, use blocking concurrency limits.

The poller checks the channel and ordering of the whole page before processing it.
For human messages, the author ID must be a decimal Discord ID string and the
content must be a string (possibly empty). Malformed values stop admission
before the subscription advances past that message.
Each image ID must be valid and unique across all attachments on the message,
including non-images. Each subscription commits its cursor and all jobs for one
message together on the same Solid Queue database connection. A discard or a
callback that rolls back a job leaves that subscription's cursor in place for
retry after restart.

Active Job omits arguments from its logs for workflows declaring a Discord
trigger. This applies to every trigger on that workflow. Dashboard admission
jobs also omit arguments. Active Record skips SQL debug lines for Solid Queue
job creation and updates, including promotion of blocked jobs. The queue still
stores message content. Database server logs and raw SQL traces can contain it.
Keep queue, dashboard and log access private and avoid including payloads in
workflow logs and exception messages.

Enable Read Message History and Message Content before the first poll. Discord
can return an empty history or omit attachment data when these permissions are
missing. Restoring access can expose older messages after an empty initial read,
and messages already passed by the cursor will not be revisited.

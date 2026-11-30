# Private Agent history and artifacts

The source device owns conversation writes. The owner can read from another registered
device or an authenticated browser. Project attribution adds a current project-access
check; it does not share the conversation or artifact with the project or administrators.

`POST /v1/agent-sessions/{id}/turns` creates or updates an incremental session. Send
`sync_sequence` (1 for creation, then exactly the previous accepted sequence + 1),
`local_updated_at`, and at most 100 changed `messages`. The first request also requires
`session` metadata (`title`, `agent`, `workspace_label`, `state`, and optional project,
role, model and effort fields). Later requests can omit metadata. The agent and project
cannot change after incremental synchronization starts.

Each message has a stable `id`, `role`, `text`, optional `created_at`, optional `final`
and an `operation`: `replace` (default) sends the current complete message text, while
`append` sends only its new suffix. Existing text can only grow by a prefix-preserving
update; finalized messages cannot be changed. Use a new message ID for a correction or
continuation. A message is limited to 1,000,000 characters, a batch to 100 messages and
the ordinary request body limit, while total session history has no snapshot-size cap.
Retry the exact batch with its original sequence and Idempotency-Key. Durable batch
fingerprints also recognize retries under a new key or after the HTTP cache expires;
different content at an already accepted sequence produces 409. A retry acknowledges
the originally accepted batch, so its summary may precede later accepted batches.

The server assigns stable, ascending message `sequence` values. Read history through
`GET /v1/agent-sessions/{id}/turns?after=0&limit=50`, then pass `next_cursor` as `after`.
Use `GET /v1/agent-sessions/{id}/turns/{message_id}` to refresh a streamed message.
The existing event bus emits `agent_session.turns_synced` only to the owner, containing
the accepted synchronization sequence, changed message IDs and message count. It never
contains message bodies. Clients use this metadata to refresh affected messages; they
can rebuild from paginated history if their event cursor expires.

The legacy 8 MiB snapshot endpoint remains available for legacy sessions. The first
incremental write imports its history once and clears the old JSONB copy, preserving
IDs and ordering. After promotion, snapshot writes return 409. Session detail without
`limit` preserves the original complete-history contract, including after promotion,
so existing browser clients do not silently lose later messages. New clients use
`/turns` pages or explicitly request `limit` on detail for a bounded first page with
`next_cursor`. Full legacy detail can be large; incremental upload and paginated
readers never need that compatibility response. The turns endpoint also pages legacy history.

`POST /v1/artifacts` creates an owner-private handoff card with `session_id`, `message_id`,
`title`, `kind` (`document`, `code_diff`, `preview`, or `text`) and at least one existing
`asset_version_id`, public HTTPS `preview_url`, or `content` text. Project is derived
from the session; an explicitly supplied project must match. Referenced assets must be
currently accessible and have the same project as the session. Preview links are
stored only; the server does not fetch or validate their remote content or availability.

`GET /v1/artifacts` supports owner-only project/session filters and cursor pagination;
detail returns the card and its authorized asset download path. `GET /v1/artifacts/{id}/source`
returns the source session metadata and source message. `PATCH /v1/artifacts/{id}` edits
title/content with `If-Match`, preserving source references. Reads and cached mutations
recheck project and asset access. A legacy source session with artifacts cannot change
project. Neither card editing nor project attribution publishes content, calls a model,
starts a CLI, or creates tasks or customer deliveries.

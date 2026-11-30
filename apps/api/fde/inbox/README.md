# Personal capture inbox

All inbox reads and writes belong to the source owner. Project attribution keeps
the inbox and its original assets private; it does not submit or publish them to
other project members.

- `POST /v1/inbox` accepts manual notes/imports and private uploaded versions.
  Repeated imports of the same owner/version return the existing item without
  overwriting its edits. Clients should also reuse their `Idempotency-Key` when
  retrying a request. Browser recordings use `manual_upload` with optional
  `metadata.capture_id` and `metadata.capture_mode`; they do not claim native
  continuous capture.
- `GET /v1/inbox` retains ascending ID pagination by default. `order=recent`
  reverses the order and its `after` cursor direction. Keep the same order while
  following a cursor. List and detail responses include confirmed `project_ids`.
- `PATCH /v1/inbox/{id}` accepts `title`, `note`, and `source_reference` independently.
  `source_reference` may be null. `note` is stored in metadata and accepts up to
  100000 characters. Other metadata and immutable source references are preserved.
  The last 20 previous editable snapshots remain in private `metadata.edit_history`;
  audit records contain revision numbers and changed field names only.
- `POST /v1/inbox/{id}/assign` accepts `{ "project_id": "..." }`, or null to
  return an item to unassigned status. It atomically updates the candidate and
  all confirmed source assets, preserving links still referenced by another
  confirmed inbox item. New destinations require project read permission.
  Explicit cross-project candidates or multiple confirmed projects require the
  existing candidate review flow; the shortcut returns
  `409 inbox_cross_project_assignment` instead of replacing them.
- Both editing and assignment require `If-Match`; conflicts return the current
  revision. They return the full item detail, including candidates.

Native capture stop creates or reuses one inbox item for the entire session.
Later cloud-confirmed segments from all tracks inherit that item's confirmed
project attribution. Repeated native inbox creation reuses the same item.
Track/segment uploads do not create separate inbox items. Gap/corrupt-tail state
remains partial; pending uploads remain unknown until confirmed.

Private attribution deliberately does not add files to shared project sync
baselines. Publication/submission remains a separate explicit operation.

# Persona registry

`GET /v1/personas` returns bounded, paginated summaries. It includes six immutable
built-in roles and accessible custom roles. Optional `project_id` narrows project
roles while retaining personal, team, and built-in roles; `scope` selects one scope.
`GET /v1/personas/{id}` loads the charter, workflow rules, and full playbook.

`POST /v1/personas` creates a custom role. `PATCH /v1/personas/{id}` changes content
or archives it using `If-Match`. All writes require `Idempotency-Key`. Scope is
immutable; copy the detail into a new create request to customize a built-in or
share an existing role elsewhere. Built-in IDs are stable `builtin-*` strings,
with an explicit revision that changes when their instruction content changes.

Private roles belong exclusively to their owner, including against administrator
reads. Project roles use project read/edit permissions. Team roles are readable
by internal members and writable only by a currently reauthenticated administrator.
Events contain metadata only: project events reach authorized project readers;
non-project changes are private events for the acting principal. Other team
members obtain current shared role revisions when refreshing the registry.

Recommended thinking effort is advice, not a model override or a guarantee about
context retention. Clients load long playbooks only when needed and preserve the
selected role revision in their own session context.

# Project living brief

`GET /v1/projects/{id}/brief` returns effective context, initially empty at revision
0. `PUT` replaces it from an authenticated browser session using its `If-Match`
revision (0 for first save). The six fields are `goal`, `constraints`, `decisions`,
`glossary` (term/meaning pairs), `blockers`, and `next_actions`. Text is limited to
2,400 characters total, with additional per-field and list bounds; this is not an
exact token budget.

`POST /v1/projects/{id}/brief/proposals` creates a pending replacement against
`base_revision`. Device submissions have server-derived device provenance and
cannot claim a human source. Browser submissions may identify human or AI origin.
`GET` on that collection lists proposals, pending by default, filtered by `state`.

`POST /v1/projects/{id}/brief/proposals/{proposal_id}/decision` explicitly accepts
or rejects from an authenticated browser session. `If-Match` refers to the proposal
revision; acceptance also requires that the effective brief still matches its
`base_revision`. Stale proposals must be reviewed and resubmitted. Device tokens
cannot edit or decide, even by replaying another request's idempotency key. Project
edit permission is required for every write; project readers can see the brief and
proposals. All mutations use the existing encrypted idempotency cache and audit
metadata without copying brief content into events.

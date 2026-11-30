# Assets and resource services

These modules implement cloud assets, private collection metadata, durable processing inputs,
and permission-filtered search. They do not record desktop media or implement a local sync engine.

## Storage and versions

Production uses the configured S3 endpoint. There is no local-file fallback. Uploads use
`POST /v1/uploads` (or `/v1/portal/uploads`), server-sized multipart uploads, completion,
background SHA-256/size verification, and a separate conditional commit. Responses include
`part_size` (8 MiB) and `part_count`; each part URL is valid for 300 seconds and binds its exact
Content-Length. The server selects every object key. Completion requires If-Match on the upload;
replacing a version requires If-Match on the asset and the original `base_version_id`.

Unverified and quarantined uploads cannot be committed. The commit path rechecks current
permissions. Existing versions are immutable; restore makes a new version referencing the
historical bytes. Deleting an asset immediately makes downloads, search and processing results
unavailable, then schedules retryable object/derived cleanup. Project-scoped content is deduplicated
by SHA-256; private content has an additional owner boundary. Blob lifecycle locks and references
include verified, uncommitted uploads so cleanup cannot erase a concurrent commit's bytes.

Configure S3 lifecycle protection on `uploads/`: abort incomplete multipart uploads after one day,
and remove temporary objects after two days. This catches external uploads orphaned by a failed DB
transaction. Do not apply this TTL to `projects/` or `private/`. Registered expiry cleanup is exposed
as the `assets.expire_uploads` job; staged bytes are removed by `assets.cleanup_upload` after commit.

An explicit retention policy is set with `PUT /v1/assets/{id}/retention` and If-Match. `expires_at`
controls immediate read availability; `retain_until` independently holds physical bytes while
the source remains unavailable. Every policy change requires a reason. Maintenance applies only
recorded policies, writes lifecycle records, and returns system-event metadata for the scheduler.
`maintain_lifecycle(db, after=None, limit=100)`, `expire_uploads(db, limit=100)` and
`sync.prune_all(db, after=None, limit=100)` are bounded maintenance entry points. Physical purge
deletes every S3 version and delete marker for exactly one key; similarly prefixed keys and valid
shared references are preserved. Copy retries reconcile the destination hash/size before writing.
All S3 writes use the shared storage-effect fence. Backup copies still follow their separate,
explicit backup retention policy.

Downloads are controlled attachment responses with no-store and nosniff. Portal downloads always
call `delivery.service.portal_version_allowed` for the exact published version. Ordinary customer
submission rights cannot read arbitrary project files. `get_version` permits a customer to read
only their own explicitly submitted snapshot; this does not bypass the portal download projection.

## Service contracts

`assets.service` exports:

- `get_version(db, actor, version_id)` and `read_version_bytes(...)`: permission checks and source availability.
- `validate_release_versions(db, actor, project_id, version_ids)`: only this project's internal versions.
- `invalidate_asset(db, actor, asset_id)`: tombstone content and invalidate all derived data; API deletion also records sync/audit/events.
- `lock_version_access(db, actor, version_id)`: refresh and lock original availability before a worker writes derived results.
- `submit_private_versions(ctx, project_id, version_ids)`: only an explicit portal submission; copies customer-owned private originals into new project snapshots, preserving the private sources and auditing the sharing action.
- `assign_private_asset(ctx, asset_id, project_id)`: adds only a private project association. It never changes the audience or calls the explicit submission service.
- `list_project_versions(...)`: active internal asset metadata for sync baselines.
- `list_project_version_metadata(...)` and `search_visibility_query(...)`: current source state for rebuilt/search indexes without cross-module ORM imports.

`ingestion.service` exports `handle_job(db, job_dict)`, `get_text_spans(db, actor, version_id)`
(returns `{text, locator}`), `parsed_versions(...)`, and `invalidate_versions(...)`.

Worker kinds are `assets.verify_upload`, `assets.cleanup_upload`, `assets.cleanup`,
`assets.expire_uploads`, `ingestion.parse`, `ingestion.model`, `search.reindex`, and `sync.prune`.
Maintenance jobs must be enqueued by the deployment's maintenance command/schedule. A job result
that says parser `unavailable` is an observed lack of configured isolation, not successful parsing.

## Sync and collection boundaries

Sync positions are allocated while holding a project cursor row lock through transaction commit.
`sync.prune` expires change/tombstone history after 90 days and advances the minimum cursor;
requests before this cursor return 410. Baseline snapshots contain active internal assets and are
paged in at most 100 items. A device must explicitly acknowledge its baseline token before using
the upload writer contract. A root is unique by authenticated device plus canonical-directory
fingerprint; the Mac agent remains responsible for validating its local directory identity/lock.
After applying incremental changes, `POST /v1/sync/roots/{id}/cursor` acknowledges the returned
cursor with its baseline token and If-Match root revision; continuously active devices therefore
advance their retention boundary without unnecessary baseline resets.
New uploads cannot recreate a path retained by a deleted asset; historical restore is explicit.

Capture sessions and their screen, system-audio, microphone and camera tracks are private. Segment
seal manifests include independent track, sequence, increasing media times, hash, size, encoding,
initialization dependency, and durable-local status. Only a committed private asset version with
matching hash/size can confirm cloud retention. A corrupt tail is never reported as successfully
captured. `local_cleanup_allowed` becomes true only after cloud confirmation; it does not erase
the local copy. `validate_media_anchor(...)` checks an owner-accessible session/track/confirmed
version and bounds the local media interval. Capture gaps are explicit records, not inferred from
static screen pixels. Local recording and long-duration evidence are separate Mac acceptance.

The inbox records manual imports as manual, keeps completeness and project-candidate states,
and retains private ownership even after project attribution. A system administrator does not gain
private-content access by role alone.

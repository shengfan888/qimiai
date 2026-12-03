import hashlib
import re
import unicodedata
from datetime import timedelta
from pathlib import PurePosixPath

from sqlalchemy import and_, case, exists, literal, or_, select, text

from fde.access.service import authorize
from fde.assets.models import Asset, AssetAssociation, AssetVersion, LifecycleRecord, UploadSession
from fde.assets.storage import get_store
from fde.core.db import new_id, utcnow
from fde.core.errors import Problem

VERSION_FIELDS = (
    "id", "asset_id", "project_id", "sha256", "size", "storage_key", "filename", "media_type"
)
PART_SIZE = 8 * 1024**2


def available(row):
    return row.status == "active" and (row.expires_at is None or row.expires_at > utcnow())


def _copy_verified(db, source, target, sha256, size):
    from fde.processing.service import storage_effect

    store = get_store()
    # Reconcile a previous lost copy response before another versioned S3 write.
    if not store.matches(target, sha256, size):
        with storage_effect(db):
            store.copy(source, target)


def _purge(db, key):
    from fde.processing.service import storage_effect

    return get_store().purge(key, guard=lambda: storage_effect(db))


def clean_path(value: str) -> str:
    value = unicodedata.normalize("NFC", value)
    pieces = value.split("/")
    if (not value or len(value) > 1024 or value.startswith("/") or "\\" in value
            or any(ord(char) < 32 for char in value)
            or any(piece in {"", ".", "..", ".git"} for piece in pieces)
            or any(len(piece.encode("utf-8")) > 255 for piece in pieces)):
        raise Problem(422, "invalid_asset_path", "Use a relative, normalized ordinary-file path.")
    return value


def asset_authorize(db, actor, asset, *, edit=False):
    if not edit and getattr(actor, "kind", "") == "customer" and asset.submitted_by_id == actor.id:
        authorize(db, actor, "portal.read", asset.project_id)
    elif asset.audience == "private":
        authorize(db, actor, "private.edit" if edit else "private.read", asset.project_id,
                  audience="private", owner_id=asset.owner_id, participants=asset.participants)
    else:
        authorize(db, actor, "project.edit" if edit else "project.read", asset.project_id)


def _asset(db, asset_id, *, lock=False, allow_deleted=False):
    stmt = select(Asset).where(Asset.id == asset_id)
    if lock:
        stmt = stmt.with_for_update()
    row = db.scalar(stmt.execution_options(populate_existing=lock))
    if row is None:
        raise Problem(404, "asset_not_found", "Asset not found.")
    if not available(row) and not allow_deleted:
        raise Problem(410, "asset_deleted", "The asset has been deleted; explicit recovery is required.")
    return row


def _authorized_asset(db, actor, asset_id, *, allow_deleted=False):
    row = _asset(db, asset_id, allow_deleted=True)
    asset_authorize(db, actor, row, edit=True)
    return _asset(db, asset_id, lock=True, allow_deleted=allow_deleted)


def get_asset(db, actor, asset_id, *, allow_deleted=False):
    row = _asset(db, asset_id, allow_deleted=True)
    asset_authorize(db, actor, row)
    if not available(row) and not allow_deleted:
        raise Problem(410, "asset_deleted", "The asset has been deleted.")
    return asset_dict(row)


def asset_dict(row):
    return {key: getattr(row, key) for key in (
        "id", "revision", "project_id", "filename", "path", "audience", "owner_id",
        "current_version_id", "status", "created_at", "updated_at", "expires_at", "retain_until",
        "retention_reason", "deletion_reason", "erasure_state"
    )}


def get_version(db, actor, version_id):
    version = db.get(AssetVersion, version_id)
    if version is None:
        raise Problem(404, "version_not_found", "Asset version not found.")
    asset = _asset(db, version.asset_id, allow_deleted=True)
    asset_authorize(db, actor, asset)
    if version.deleted_at or not available(asset):
        raise Problem(410, "asset_deleted", "Asset content is unavailable under its deletion or expiry policy.")
    db.info.setdefault("asset_version_guards", set()).add(version_id)
    result = {key: getattr(version, key) for key in VERSION_FIELDS}
    result.update(audience=asset.audience, owner_id=asset.owner_id,
                  participants=asset.participants, revision=version.revision,
                  display_filename=asset.filename)
    return result


def portal_version(db, actor, version_id):
    from fde.delivery.service import portal_version_allowed

    if not portal_version_allowed(db, actor, version_id):
        raise Problem(404, "version_not_found", "This version is not in an accessible release.")
    version = db.get(AssetVersion, version_id)
    if version is None or version.deleted_at:
        raise Problem(410, "asset_deleted", "The released payload has been removed.")
    asset = _asset(db, version.asset_id, allow_deleted=True)
    if not available(asset):
        raise Problem(410, "asset_deleted", "The fixed release remains recorded, but its payload was removed or expired.")
    db.info.setdefault("portal_version_guards", set()).add(version_id)
    return {key: getattr(version, key) for key in VERSION_FIELDS}


def validate_release_versions(db, actor, project_id, version_ids):
    authorize(db, actor, "project.read", project_id)
    result = []
    for version_id in dict.fromkeys(version_ids):
        version = get_version(db, actor, version_id)
        if version["project_id"] != project_id or version["audience"] != "internal":
            raise Problem(409, "release_asset_audience", "Only this project's internal assets may be released.")
        result.append(version)
    return result


def read_version_bytes(db, actor, version_id):
    version = get_version(db, actor, version_id)
    return b"".join(get_store().chunks(version["storage_key"]))


def lock_version_access(db, actor, version_id, *, portal=False):
    version = db.scalar(select(AssetVersion).where(AssetVersion.id == version_id)
                        .execution_options(populate_existing=True))
    if version is None:
        raise Problem(404, "version_not_found", "Asset version not found.")
    db.scalar(select(Asset).where(Asset.id == version.asset_id).with_for_update()
              .execution_options(populate_existing=True))
    return portal_version(db, actor, version_id) if portal else get_version(db, actor, version_id)


def lock_cached_version(db, actor, version_id, *, portal=False):
    return lock_version_access(db, actor, version_id, portal=portal)


def upload_dict(row):
    return {**{key: getattr(row, key) for key in (
        "id", "revision", "project_id", "asset_id", "filename", "expected_size", "status",
        "base_version_id", "expires_at", "failure_code", "committed_version_id"
    )}, "part_size": PART_SIZE, "part_count": (row.expected_size + PART_SIZE - 1) // PART_SIZE}


def get_upload(db, actor, upload_id, *, lock=False):
    stmt = select(UploadSession).where(UploadSession.id == upload_id)
    if lock:
        stmt = stmt.with_for_update()
    row = db.scalar(stmt)
    if row is None:
        raise Problem(404, "upload_not_found", "Upload session not found.")
    authorize(db, actor, "private.edit", audience="private", owner_id=row.owner_id)
    if row.project_id and getattr(actor, "kind", "") == "customer":
        authorize(db, actor, "portal.submit", row.project_id)
    elif row.project_id:
        authorize(db, actor, "project.edit" if row.audience == "internal" else "project.read", row.project_id)
    if row.expires_at <= utcnow() and row.status not in {"committed", "quarantined"}:
        raise Problem(410, "upload_expired", "This upload session has expired.")
    return row


def create_upload(ctx, data, *, portal=False):
    path = clean_path(data.path or data.filename)
    filename = PurePosixPath(path).name
    if clean_path(data.filename) != filename:
        raise Problem(422, "filename_mismatch", "filename must match the path's final component.")
    if portal:
        if not data.project_id:
            raise Problem(422, "project_required", "A portal upload requires a project.")
        ctx.require("portal.submit", data.project_id)
        if data.audience != "private":
            raise Problem(403, "portal_upload_private", "Portal uploads remain private until explicitly reviewed.")
    elif data.audience == "internal":
        if not data.project_id:
            raise Problem(422, "project_required", "Internal uploads require a project.")
        ctx.require("project.edit", data.project_id)
    elif data.project_id:
        ctx.require("project.read", data.project_id)
    if data.asset_id:
        existing = _asset(ctx.db, data.asset_id)
        asset_authorize(ctx.db, ctx.actor, existing, edit=True)
        if (existing.project_id != data.project_id or existing.audience != data.audience
                or existing.path != path):
            raise Problem(409, "upload_target_mismatch", "Upload target must match the existing asset.")
        if existing.current_version_id != data.base_version_id:
            raise Problem(409, "base_version_conflict", "The asset changed.", current_version=existing.current_version_id)
    elif data.base_version_id:
        raise Problem(422, "unexpected_base_version", "A new asset cannot have a base version.")
    upload_id = new_id()
    key = f"uploads/{ctx.actor.id}/{upload_id}"
    from fde.processing.service import storage_effect
    with storage_effect(ctx.db):
        multipart_id = get_store().initiate(key, data.media_type)
    row = UploadSession(
        id=upload_id, project_id=data.project_id, owner_id=ctx.actor.id, asset_id=data.asset_id,
        audience=data.audience, filename=filename, path=path, expected_size=data.size,
        media_type=data.media_type, base_version_id=data.base_version_id, object_key=key,
        multipart_id=multipart_id, expires_at=utcnow() + timedelta(hours=24), status="uploading"
    )
    ctx.db.add(row)
    ctx.db.flush()
    ctx.audit("asset.upload_started", data.project_id, row.id)
    return upload_dict(row)


def complete_upload(ctx, upload_id, data):
    from fde.processing.service import enqueue

    row = get_upload(ctx.db, ctx.actor, upload_id, lock=True)
    ctx.version(row)
    if row.status != "uploading":
        raise Problem(409, "upload_state", "Only an uploading session can be completed.")
    parts = [{"PartNumber": part.number, "ETag": part.etag} for part in data.parts]
    numbers = [part["PartNumber"] for part in parts]
    if numbers != list(range(1, len(parts) + 1)):
        raise Problem(422, "invalid_parts", "Parts must be unique and contiguous starting at one.")
    if len(parts) != (row.expected_size + PART_SIZE - 1) // PART_SIZE:
        raise Problem(422, "invalid_part_count", "Supply every server-sized part for the declared content length.")
    from fde.processing.service import storage_effect
    with storage_effect(ctx.db):
        get_store().complete(row.object_key, row.multipart_id, parts)
    row.expected_sha256 = data.sha256.lower()
    row.parts = parts
    row.status = "pending_verification"
    row.revision += 1
    job = enqueue(ctx.db, kind="assets.verify_upload", project_id=row.project_id,
                  actor_id=ctx.actor.id, payload={"upload_id": row.id},
                  idempotency_key=f"upload-verification:{row.id}")
    return {**upload_dict(row), "job_id": job["id"]}


def verify_upload(db, job):
    row = db.scalar(select(UploadSession).where(UploadSession.id == job["payload"]["upload_id"]).with_for_update())
    if row is None:
        return {"status": "gone"}
    if row.status != "pending_verification":
        return {"status": row.status}
    store = get_store()
    digest, size = hashlib.sha256(), 0
    for chunk in store.chunks(row.object_key):
        size += len(chunk)
        digest.update(chunk)
        if size > row.expected_size:
            break
    row.actual_sha256, row.actual_size = digest.hexdigest(), size
    row.verification_attempts += 1
    row.revision += 1
    if size != row.expected_size or row.actual_sha256 != row.expected_sha256:
        row.status = "quarantined"
        row.failure_code = "size_mismatch" if size != row.expected_size else "sha256_mismatch"
        return {"status": row.status, "reason": row.failure_code}
    prefix = (f"projects/{row.project_id}" if row.audience == "internal"
              else f"private/{row.owner_id}/projects/{row.project_id or 'inbox'}")
    row.verified_key = f"{prefix}/blobs/sha256/{row.actual_sha256}"
    _blob_lock(db, row.verified_key)
    _copy_verified(db, row.object_key, row.verified_key, row.actual_sha256, size)
    row.status = "verified"
    return {"status": "verified", "sha256": row.actual_sha256, "size": size}


def _blob_lock(db, key):
    db.execute(text("SELECT pg_advisory_xact_lock(hashtextextended(:key, 0))"), {"key": "blob:" + key})


def _blob_referenced(db, key, *, exclude_upload_id=None):
    live = db.scalar(select(AssetVersion.id).join(Asset, Asset.id == AssetVersion.asset_id).where(
        AssetVersion.storage_key == key,
        or_(AssetVersion.deleted_at.is_(None), Asset.retain_until > utcnow())).limit(1))
    if live:
        return True
    uploads = select(UploadSession.id).where(UploadSession.verified_key == key,
              UploadSession.status == "verified", UploadSession.expires_at > utcnow())
    if exclude_upload_id:
        uploads = uploads.where(UploadSession.id != exclude_upload_id)
    return db.scalar(uploads.limit(1)) is not None


def _change(ctx, row, kind, payload=None):
    from fde.sync.service import record_change

    if row.project_id and row.audience == "internal":
        record_change(ctx.db, row.project_id, row.id, kind, payload or asset_dict(row))
    ctx.emit(f"asset.{kind}", row.project_id, row.id, row.revision, payload=payload,
             audience=row.audience, owner_id=row.owner_id, participants=row.participants)
    ctx.audit(f"asset.{kind}", row.project_id, row.id)


def commit_upload(ctx, upload_id, data):
    from fde.processing.service import enqueue

    upload = get_upload(ctx.db, ctx.actor, upload_id, lock=True)
    if upload.status == "committed":
        return get_version(ctx.db, ctx.actor, upload.committed_version_id)
    if upload.status != "verified":
        raise Problem(409, "upload_not_verified", "Only a verified upload can become an asset version.")
    if upload.base_version_id != data.base_version_id:
        raise Problem(409, "base_version_conflict", "The upload's original base version cannot change.")
    if data.sync_root_id:
        from fde.sync.service import validate_writer
        root = validate_writer(ctx.db, ctx.actor, data.sync_root_id, data.baseline_token, data.sync_cursor)
        if root.project_id != upload.project_id or upload.audience != "internal":
            raise Problem(403, "sync_upload_scope", "Sync uploads must belong to the root's internal project scope.")
    if upload.asset_id:
        asset = _asset(ctx.db, upload.asset_id, lock=True, allow_deleted=True)
        asset_authorize(ctx.db, ctx.actor, asset, edit=True)
        ctx.version(asset)
        if not available(asset):
            raise Problem(409, "asset_tombstoned", "Deleted assets require explicit recovery; old copies cannot resurrect them.")
        if asset.current_version_id != data.base_version_id:
            raise Problem(409, "base_version_conflict", "The asset changed.", current_version=asset.current_version_id)
        asset.revision += 1
    else:
        if upload.audience == "internal":
            ctx.require("project.edit", upload.project_id)
        else:
            ctx.require("private.edit", audience="private", owner_id=upload.owner_id)
            if upload.project_id:
                ctx.require("portal.submit" if getattr(ctx.actor, "kind", "") == "customer" else "project.read", upload.project_id)
        scope = f"project:{upload.project_id}" if upload.audience == "internal" else f"private:{upload.owner_id}"
        path_key = upload.path.casefold()
        ctx.db.execute(text("SELECT pg_advisory_xact_lock(hashtextextended(:key, 0))"), {"key": scope + "/" + path_key})
        found = ctx.db.scalar(select(Asset).where(Asset.scope_key == scope, Asset.path_key == path_key))
        if found:
            raise Problem(409, "asset_path_conflict", "An asset or tombstone already owns this path.", asset_id=found.id)
        asset = Asset(id=new_id(), project_id=upload.project_id, scope_key=scope, owner_id=upload.owner_id,
                      audience=upload.audience, filename=upload.filename, path=upload.path, path_key=path_key,
                      status="active", participants=[])
        ctx.db.add(asset)
        ctx.db.flush()
    _blob_lock(ctx.db, upload.verified_key)
    version = AssetVersion(id=new_id(), asset_id=asset.id, project_id=asset.project_id,
                           upload_id=upload.id, sha256=upload.actual_sha256, size=upload.actual_size,
                           storage_key=upload.verified_key, filename=upload.filename,
                           media_type=upload.media_type, manifest=data.manifest)
    ctx.db.add(version)
    ctx.db.flush()
    asset.current_version_id = version.id
    upload.asset_id, upload.committed_version_id, upload.status = asset.id, version.id, "committed"
    upload.revision += 1
    _change(ctx, asset, "committed")
    from fde.search.service import index_spans
    index_spans(ctx.db, ctx.actor, version.id, [])
    enqueue(ctx.db, kind="ingestion.parse", project_id=asset.project_id, actor_id=ctx.actor.id,
            payload={"version_id": version.id}, idempotency_key=f"parse:{version.id}:native-v1")
    enqueue(ctx.db, kind="assets.cleanup_upload", project_id=asset.project_id, actor_id=ctx.actor.id,
            payload={"upload_id": upload.id}, idempotency_key=f"cleanup-upload:{upload.id}")
    return {**get_version(ctx.db, ctx.actor, version.id), "asset_revision": asset.revision}


def restore_version(ctx, asset_id, version_id):
    asset = _authorized_asset(ctx.db, ctx.actor, asset_id, allow_deleted=True)
    asset_authorize(ctx.db, ctx.actor, asset, edit=True)
    ctx.version(asset)
    source = ctx.db.get(AssetVersion, version_id)
    if source is None or source.asset_id != asset.id or source.deleted_at:
        raise Problem(409, "version_unavailable", "The requested historical content is unavailable.")
    if not available(asset):
        raise Problem(410, "asset_deleted", "Deleted payloads cannot be restored after erasure.")
    version = AssetVersion(id=new_id(), asset_id=asset.id, project_id=asset.project_id,
                           sha256=source.sha256, size=source.size, storage_key=source.storage_key,
                           filename=source.filename, media_type=source.media_type,
                           restored_from_id=source.id, manifest=source.manifest)
    ctx.db.add(version)
    ctx.db.flush()
    asset.current_version_id = version.id
    asset.revision += 1
    _change(ctx, asset, "restored")
    from fde.search.service import index_spans
    index_spans(ctx.db, ctx.actor, version.id, [])
    from fde.processing.service import enqueue
    enqueue(ctx.db, kind="ingestion.parse", project_id=asset.project_id, actor_id=ctx.actor.id,
            payload={"version_id": version.id}, idempotency_key=f"parse:{version.id}:native-v1")
    return {**get_version(ctx.db, ctx.actor, version.id), "asset_revision": asset.revision}


def _invalidate(db, row, reason, actor_id=None):
    from fde.identity.service import invalidate_asset_responses
    from fde.ingestion.service import invalidate_versions

    versions = list(db.scalars(select(AssetVersion).where(AssetVersion.asset_id == row.id)))
    row.status, row.deleted_at, row.deletion_reason = "deleted", utcnow(), reason
    row.erasure_state = "retained" if row.retain_until and row.retain_until > utcnow() else "pending"
    row.revision += 1
    for version in versions:
        version.deleted_at = row.deleted_at
    ids = [version.id for version in versions]
    invalidate_asset_responses(db, ids)
    invalidate_versions(db, ids)
    db.add(LifecycleRecord(asset_id=row.id, actor_id=actor_id, action="invalidated",
                          details={"reason": reason, "erasure_state": row.erasure_state}))


def invalidate_asset(db, actor, asset_id):
    from fde.processing.service import enqueue

    row = _authorized_asset(db, actor, asset_id, allow_deleted=True)
    asset_authorize(db, actor, row, edit=True)
    _invalidate(db, row, "explicit_deletion", actor.id)
    enqueue(db, kind="assets.cleanup", project_id=row.project_id, actor_id=actor.id,
            payload={"asset_id": row.id}, idempotency_key=f"erase:{row.id}:{row.revision}")
    return asset_dict(row)


def delete_asset(ctx, asset_id):
    row = _authorized_asset(ctx.db, ctx.actor, asset_id, allow_deleted=True)
    asset_authorize(ctx.db, ctx.actor, row, edit=True)
    ctx.version(row)
    result = invalidate_asset(ctx.db, ctx.actor, asset_id)
    _change(ctx, row, "deleted", {"asset_id": row.id, "path": row.path, "tombstone": True})
    return result


def set_retention(ctx, asset_id, data):
    row = _authorized_asset(ctx.db, ctx.actor, asset_id, allow_deleted=True)
    asset_authorize(ctx.db, ctx.actor, row, edit=True)
    if row.audience == "internal":
        ctx.require("project.manage", row.project_id)
    ctx.version(row)
    if row.erasure_state == "purged":
        raise Problem(410, "asset_purged", "Already erased bytes cannot receive a new retention hold.")
    for value in (data.expires_at, data.retain_until):
        if value is not None and value.tzinfo is None:
            raise Problem(422, "timezone_required", "Retention timestamps must include a timezone.")
    row.expires_at, row.retain_until, row.retention_reason = data.expires_at, data.retain_until, data.reason
    if row.status == "deleted":
        row.erasure_state = "retained" if row.retain_until and row.retain_until > utcnow() else "pending"
    row.revision += 1
    ctx.db.add(LifecycleRecord(asset_id=row.id, actor_id=ctx.actor.id, action="policy_changed",
        details={"expires_at": data.expires_at.isoformat() if data.expires_at else None,
                 "retain_until": data.retain_until.isoformat() if data.retain_until else None,
                 "reason": data.reason}))
    ctx.audit("asset.retention_changed", row.project_id, row.id)
    return asset_dict(row)


def cleanup_asset(db, job):
    from fde.ingestion.service import cleanup_derived
    from fde.processing.service import fence_result, storage_effect

    asset_id = job["payload"]["asset_id"]
    fence_result(db)
    row = _asset(db, asset_id, lock=True, allow_deleted=True)
    if row.status != "deleted":
        return {"status": "active", "objects_deleted": 0}
    if row.retain_until and row.retain_until > utcnow():
        row.erasure_state = "retained"
        return {"status": "retained", "retain_until": row.retain_until.isoformat(), "objects_deleted": 0}
    versions = list(db.scalars(select(AssetVersion).where(AssetVersion.asset_id == asset_id)))
    deleted, version_count, shared = 0, 0, 0
    for key in sorted({version.storage_key for version in versions if version.deleted_at}):
        _blob_lock(db, key)
        if _blob_referenced(db, key):
            shared += 1
        else:
            version_count += _purge(db, key)
            deleted += 1
    for upload in db.scalars(select(UploadSession).where(UploadSession.asset_id == asset_id)):
        if upload.status == "uploading" and upload.multipart_id:
            with storage_effect(db):
                get_store().abort(upload.object_key, upload.multipart_id)
        _purge(db, upload.object_key)
    derivatives_deleted = cleanup_derived(db, [version.id for version in versions])
    state = "shared_retained" if shared else "purged"
    if row.erasure_state != state:
        row.erasure_state = state
        row.revision += 1
    db.add(LifecycleRecord(asset_id=row.id, action="cleanup_checked", details={
        "erasure_state": row.erasure_state, "keys_purged": deleted, "versions_purged": version_count,
        "shared_keys_retained": shared}))
    return {"status": row.erasure_state, "objects_deleted": deleted, "object_versions_deleted": version_count,
            "derivatives_deleted": derivatives_deleted, "shared_keys_retained": shared}


def cleanup_upload(db, job):
    row = db.get(UploadSession, job["payload"]["upload_id"])
    if row is None or row.status != "committed":
        return {"status": "not_committed"}
    return {"status": "cleaned", "versions_deleted": _purge(db, row.object_key)}


def delete_derived_blob(db, storage_key):
    """Only registered derivative keys may enter this service boundary."""
    return _purge(db, storage_key)


def expire_uploads(db, *, limit=100):
    from fde.processing.service import fence_result, storage_effect

    if not 1 <= limit <= 100:
        raise ValueError("limit must be 1..100")
    fence_result(db)
    rows = db.scalars(select(UploadSession).where(
        UploadSession.expires_at <= utcnow(), UploadSession.status.not_in(["expired", "committed"])
    ).order_by(UploadSession.id).limit(limit + 1).with_for_update(skip_locked=True)).all()
    for row in rows[:limit]:
        store = get_store()
        if row.status == "uploading" and row.multipart_id:
            with storage_effect(db):
                store.abort(row.object_key, row.multipart_id)
        _purge(db, row.object_key)
        if row.verified_key:
            _blob_lock(db, row.verified_key)
            if not _blob_referenced(db, row.verified_key, exclude_upload_id=row.id):
                _purge(db, row.verified_key)
        row.status = "expired"
        row.revision += 1
    return {"expired": min(len(rows), limit), "has_more": len(rows) > limit}


def maintain_lifecycle(db, *, after=None, limit=100):
    from fde.processing.service import fence_result
    from fde.sync.service import record_change

    if not 1 <= limit <= 100:
        raise ValueError("limit must be 1..100")
    fence_result(db)
    due = or_(and_(Asset.status == "active", Asset.expires_at <= utcnow()),
              and_(Asset.status == "deleted", Asset.erasure_state != "purged",
                   or_(Asset.retain_until.is_(None), Asset.retain_until <= utcnow())))
    stmt = select(Asset).where(due)
    if after:
        stmt = stmt.where(Asset.id > after)
    rows = db.scalars(stmt.order_by(Asset.id).limit(limit + 1).with_for_update(skip_locked=True)).all()
    events, items = [], []
    for row in rows[:limit]:
        if row.status == "active":
            _invalidate(db, row, "source_expired")
            if row.project_id and row.audience == "internal":
                record_change(db, row.project_id, row.id, "deleted",
                              {"asset_id": row.id, "path": row.path, "tombstone": True, "reason": "source_expired"})
            events.append({"type": "asset.expired", "project_id": row.project_id, "object_id": row.id,
                           "object_version": row.revision, "audience": row.audience, "owner_id": row.owner_id,
                           "participants": row.participants, "payload": {"asset_id": row.id, "deleted": True}})
        items.append({"asset_id": row.id, **cleanup_asset(db, {"payload": {"asset_id": row.id}})})
        if events and events[-1]["object_id"] == row.id:
            events[-1]["object_version"] = row.revision
    return {"items": items, "events": events, "next_cursor": rows[limit - 1].id if len(rows) > limit else None}


def list_project_versions(db, actor, project_id):
    authorize(db, actor, "project.read", project_id)
    rows = db.scalars(select(Asset).where(Asset.project_id == project_id, Asset.audience == "internal", Asset.status == "active", or_(Asset.expires_at.is_(None), Asset.expires_at > utcnow())).order_by(Asset.id)).all()
    return [asset_dict(row) for row in rows]


def list_project_version_metadata(db, actor, project_id):
    authorize(db, actor, "project.read", project_id)
    rows = db.scalars(select(AssetVersion.id).join(Asset, Asset.id == AssetVersion.asset_id).where(
        Asset.project_id == project_id, Asset.audience == "internal", Asset.status == "active",
        AssetVersion.deleted_at.is_(None), or_(Asset.expires_at.is_(None), Asset.expires_at > utcnow()))).all()
    return [get_version(db, actor, version_id) for version_id in rows]


def search_visibility_query(actor, permitted_projects, *, project_id=None):
    """A composable live-source predicate; callers never import assets ORM models."""
    if project_id is not None:
        associated = select(AssetAssociation.asset_id).where(
            AssetAssociation.project_id == project_id,
            AssetAssociation.owner_id == actor.id,
        )
        visibility = or_(
            and_(Asset.audience == "internal", Asset.project_id == project_id,
                 Asset.project_id.in_(permitted_projects)),
            and_(Asset.audience == "private",
                 or_(Asset.project_id == project_id, Asset.id.in_(associated)),
                 or_(Asset.owner_id == actor.id, Asset.participants.contains([actor.id]))),
        )
    else:
        visibility = or_(
            and_(Asset.audience == "internal", Asset.project_id.in_(permitted_projects)),
            and_(Asset.audience == "private", or_(Asset.project_id.is_(None), Asset.project_id.in_(permitted_projects)),
                 or_(Asset.owner_id == actor.id, Asset.participants.contains([actor.id]))),
        )
    return select(AssetVersion.id).join(Asset, Asset.id == AssetVersion.asset_id).where(
        Asset.status == "active", AssetVersion.deleted_at.is_(None), visibility,
        or_(Asset.expires_at.is_(None), Asset.expires_at > utcnow()))


def media_kind(media_type):
    return "audio" if media_type.startswith("audio/") else "video" if media_type.startswith("video/") else "file"


def _media_kind_expression():
    return case((AssetVersion.media_type.startswith("audio/"), literal("audio")),
        (AssetVersion.media_type.startswith("video/"), literal("video")), else_=literal("file"))


def material_version_kind(version_id):
    """Correlated projection for imported files; callers never import asset models."""
    return select(_media_kind_expression()).where(AssetVersion.id == version_id).scalar_subquery()


def material_query(actor, permitted_projects, represented_versions, *, project_id=None,
                   kind=None, query=None, unassigned=False):
    visible = or_(
        and_(Asset.audience == "internal", Asset.project_id.in_(permitted_projects)),
        and_(Asset.audience == "private",
             or_(Asset.project_id.is_(None), Asset.project_id.in_(permitted_projects)),
             or_(Asset.owner_id == actor.id, Asset.participants.contains([actor.id]))))
    statement = select(Asset.id.label("source_id"), literal("asset").label("source"),
        Asset.created_at.label("created_at")).join(AssetVersion,
            AssetVersion.id == Asset.current_version_id).where(visible,
                Asset.status == "active", AssetVersion.deleted_at.is_(None),
                or_(Asset.expires_at.is_(None), Asset.expires_at > utcnow()),
                ~Asset.current_version_id.in_(represented_versions))
    association = select(AssetAssociation.id).where(AssetAssociation.asset_id == Asset.id)
    if project_id:
        statement = statement.where(or_(Asset.project_id == project_id,
            exists(association.where(AssetAssociation.project_id == project_id))))
    if unassigned:
        statement = statement.where(Asset.project_id.is_(None), ~exists(association))
    if query:
        statement = statement.where(Asset.filename.icontains(query, autoescape=True))
    if kind:
        statement = statement.where(_media_kind_expression() == kind)
    return statement


def material_project_ids(db, actor, asset_id):
    from fde.access.service import filter_projects

    asset = get_asset(db, actor, asset_id)
    permitted = filter_projects(db, actor)
    projects = set(db.scalars(select(AssetAssociation.project_id).where(
        AssetAssociation.asset_id == asset_id, AssetAssociation.project_id.in_(permitted))))
    if asset["project_id"]:
        projects.add(asset["project_id"])
    return sorted(projects)


def share_private_version(ctx, version_id, project_id):
    """Explicit team sharing creates a project copy and retains the private original."""
    from fde.processing.service import enqueue

    ctx.require("project.edit", project_id)
    source = lock_version_access(ctx.db, ctx.actor, version_id)
    if source["audience"] != "private" or source["owner_id"] != ctx.actor.id:
        raise Problem(403, "sharing_owner_required", "只能共享自己持有的私人原件")
    if source["project_id"] and source["project_id"] != project_id:
        raise Problem(403, "sharing_project_mismatch", "原件已属于其他项目")
    asset_id, shared_version_id = new_id(), new_id()
    key = f"projects/{project_id}/blobs/sha256/{source['sha256']}"
    _blob_lock(ctx.db, key)
    _copy_verified(ctx.db, source["storage_key"], key, source["sha256"], source["size"])
    path = f"shared/{asset_id}/{source['filename']}"
    asset = Asset(id=asset_id, project_id=project_id, scope_key=f"project:{project_id}",
        filename=source["filename"], path=path, path_key=path.casefold(), audience="internal",
        owner_id=ctx.actor.id, current_version_id=shared_version_id, status="active", participants=[])
    version = AssetVersion(id=shared_version_id, asset_id=asset_id, project_id=project_id,
        sha256=source["sha256"], size=source["size"], storage_key=key,
        filename=source["filename"], media_type=source["media_type"],
        manifest={"source_version_id": version_id, "sharing_action": "explicit_team_copy"})
    ctx.db.add_all([asset, version])
    ctx.db.flush()
    _change(ctx, asset, "shared", {"asset_id": asset_id, "version_id": shared_version_id})
    enqueue(ctx.db, kind="ingestion.parse", project_id=project_id, actor_id=ctx.actor.id,
        payload={"version_id": shared_version_id}, idempotency_key=f"parse:{shared_version_id}:native-v1")
    return asset_id


def assign_private_asset(ctx, asset_id, project_id):
    asset = _authorized_asset(ctx.db, ctx.actor, asset_id)
    asset_authorize(ctx.db, ctx.actor, asset, edit=True)
    ctx.require("project.read", project_id)
    if asset.audience != "private":
        raise Problem(409, "private_asset_required", "Only a private asset can receive a private project association.")
    existing = ctx.db.scalar(select(AssetAssociation).where(AssetAssociation.asset_id == asset.id, AssetAssociation.project_id == project_id))
    if existing is None:
        ctx.db.add(AssetAssociation(asset_id=asset.id, project_id=project_id, owner_id=asset.owner_id))
    return {"asset_id": asset.id, "project_id": project_id, "audience": "private"}


def private_asset_version_ids(db, actor, asset_id):
    asset = _authorized_asset(db, actor, asset_id)
    if asset.audience != "private" or asset.owner_id != actor.id:
        raise Problem(403, "inbox_private_source", "Only the owner can change a private source's attribution.")
    return list(db.scalars(select(AssetVersion.id).where(AssetVersion.asset_id == asset_id)))


def unassign_private_asset(ctx, asset_id, project_id):
    """Remove only a private association after Inbox checks other confirmed references."""
    asset = _authorized_asset(ctx.db, ctx.actor, asset_id)
    if asset.audience != "private" or asset.owner_id != ctx.actor.id:
        raise Problem(403, "inbox_private_source", "Only the owner can change a private source's attribution.")
    row = ctx.db.scalar(select(AssetAssociation).where(
        AssetAssociation.asset_id == asset.id, AssetAssociation.project_id == project_id))
    if row:
        ctx.db.delete(row)


def submit_private_versions(ctx, project_id, version_ids):
    """Explicit portal submission creates project-visible snapshots, preserving private originals.

    Call only when the customer submits these exact attachments to the project. Merely
    suggesting or confirming an inbox project association must never call this function.
    """
    from fde.processing.service import enqueue
    from fde.search.service import index_spans

    ctx.require("portal.submit", project_id)
    result = []
    for source_id in dict.fromkeys(version_ids):
        source = lock_version_access(ctx.db, ctx.actor, source_id)
        if source["audience"] != "private" or source["owner_id"] != ctx.actor.id:
            raise Problem(403, "submission_private_source_required", "Submit only your own private uploaded originals.")
        if source["project_id"] and source["project_id"] != project_id:
            raise Problem(403, "submission_project_mismatch", "The source belongs to another project.")
        asset_id, version_id = new_id(), new_id()
        key = f"projects/{project_id}/blobs/sha256/{source['sha256']}"
        _blob_lock(ctx.db, key)
        _copy_verified(ctx.db, source["storage_key"], key, source["sha256"], source["size"])
        path = f"submissions/{asset_id}/{source['filename']}"
        asset = Asset(id=asset_id, project_id=project_id, scope_key=f"project:{project_id}",
                      filename=source["filename"], path=path, path_key=path.casefold(),
                      audience="internal", owner_id=ctx.actor.id, submitted_by_id=ctx.actor.id,
                      current_version_id=version_id, status="active", participants=[])
        version = AssetVersion(id=version_id, asset_id=asset_id, project_id=project_id,
                               sha256=source["sha256"], size=source["size"], storage_key=key,
                               filename=source["filename"], media_type=source["media_type"],
                               manifest={"source_version_id": source_id, "sharing_action": "portal_submission"})
        ctx.db.add_all([asset, version])
        ctx.db.flush()
        index_spans(ctx.db, ctx.actor, version_id, [])
        _change(ctx, asset, "submitted_shared", {"asset_id": asset_id, "version_id": version_id,
                                                 "sharing_action": "portal_submission"})
        enqueue(ctx.db, kind="ingestion.parse", project_id=project_id, actor_id=ctx.actor.id,
                payload={"version_id": version_id}, idempotency_key=f"parse:{version_id}:native-v1")
        result.append(get_version(ctx.db, ctx.actor, version_id))
    return result


def rename_asset(ctx, asset_id, path):
    asset = _authorized_asset(ctx.db, ctx.actor, asset_id)
    asset_authorize(ctx.db, ctx.actor, asset, edit=True)
    ctx.version(asset)
    path = clean_path(path)
    conflict = ctx.db.scalar(select(Asset.id).where(Asset.scope_key == asset.scope_key, Asset.path_key == path.casefold(), Asset.id != asset.id))
    if conflict:
        raise Problem(409, "asset_path_conflict", "An asset or tombstone already owns this path.")
    previous = asset.path
    asset.path, asset.path_key, asset.filename = path, path.casefold(), PurePosixPath(path).name
    asset.revision += 1
    _change(ctx, asset, "renamed", {"asset_id": asset.id, "previous_path": previous, "path": path})
    from fde.search.service import rename_asset as rename_index
    rename_index(ctx.db, ctx.actor, asset.id, asset.filename)
    return asset_dict(asset)


def validate_sha(value):
    if not re.fullmatch(r"[a-fA-F0-9]{64}", value):
        raise Problem(422, "invalid_sha256", "SHA-256 must contain exactly 64 hexadecimal characters.")
    return value.lower()

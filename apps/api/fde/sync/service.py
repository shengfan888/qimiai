import secrets
from datetime import timedelta

from fastapi.encoders import jsonable_encoder
from sqlalchemy import delete, select
from sqlalchemy.dialects.postgresql import insert

from fde.access.service import authorize
from fde.core.db import new_id, utcnow
from fde.core.errors import Problem
from fde.sync.models import Baseline, Change, ProjectCursor, SyncOperation, SyncRoot, Tombstone

RETENTION_DAYS = 90


def _cursor(db, project_id, *, lock=False):
    db.execute(insert(ProjectCursor).values(
        id=new_id(), project_id=project_id, position=0, minimum_cursor=0,
        revision=1, created_at=utcnow(), updated_at=utcnow()
    ).on_conflict_do_nothing(index_elements=[ProjectCursor.project_id]))
    stmt = select(ProjectCursor).where(ProjectCursor.project_id == project_id)
    return db.scalar(stmt.with_for_update() if lock else stmt)


def record_change(db, project_id, asset_id, kind, payload):
    # The row lock is held through commit: readers cannot pass a not-yet-committed position.
    cursor = _cursor(db, project_id, lock=True)
    cursor.position += 1
    cursor.revision += 1
    db.add(Change(project_id=project_id, position=cursor.position, asset_id=asset_id,
                  kind=kind, payload=jsonable_encoder(payload)))
    if kind == "deleted":
        existing = db.scalar(select(Tombstone).where(Tombstone.asset_id == asset_id))
        if existing:
            existing.position = cursor.position
            existing.expires_at = utcnow() + timedelta(days=RETENTION_DAYS)
        else:
            db.add(Tombstone(project_id=project_id, asset_id=asset_id, position=cursor.position,
                             path=payload["path"], expires_at=utcnow() + timedelta(days=RETENTION_DAYS)))
    return cursor.position


def changes(db, actor, project_id, after, limit=100):
    authorize(db, actor, "project.read", project_id)
    cursor = db.scalar(select(ProjectCursor).where(ProjectCursor.project_id == project_id))
    current, minimum = (cursor.position, cursor.minimum_cursor) if cursor else (0, 0)
    if after < minimum:
        raise Problem(410, "sync_cursor_expired", "Rebuild a baseline and review local conflicts before uploading.", minimum_cursor=minimum)
    if after > current:
        raise Problem(409, "sync_cursor_ahead", "Cursor is ahead of the server.", current_cursor=current)
    rows = db.scalars(select(Change).where(Change.project_id == project_id, Change.position > after)
                      .order_by(Change.position).limit(limit + 1)).all()
    items = [{"id": row.id, "position": row.position, "kind": row.kind, "asset_id": row.asset_id,
              "payload": row.payload} for row in rows[:limit]]
    return {"items": items, "cursor": items[-1]["position"] if items else after,
            "next_cursor": items[-1]["position"] if len(rows) > limit else None,
            "server_cursor": current, "retention_days": RETENTION_DAYS}


def get_root(db, actor, root_id, *, lock=False):
    stmt = select(SyncRoot).where(SyncRoot.id == root_id)
    row = db.scalar(stmt.with_for_update() if lock else stmt)
    if row is None:
        raise Problem(404, "sync_root_not_found", "Sync root not found.")
    authorize(db, actor, "project.edit", row.project_id)
    if row.owner_id != actor.id or row.device_id != getattr(actor, "device_id", None):
        raise Problem(403, "sync_writer_mismatch", "Only this root's registered device and owner may write.")
    if row.status != "active":
        raise Problem(409, "sync_root_inactive", "This sync root is inactive.")
    return row


def validate_writer(db, actor, root_id, baseline_token, cursor):
    row = get_root(db, actor, root_id, lock=True)
    current = _cursor(db, row.project_id)
    if cursor is None or cursor < current.minimum_cursor or row.accepted_cursor < current.minimum_cursor:
        raise Problem(410, "sync_cursor_expired", "A fresh baseline is required before writing.")
    if cursor > current.position:
        raise Problem(409, "sync_cursor_ahead", "Cursor is ahead of the server.")
    if not row.baseline_ready or not baseline_token or not secrets.compare_digest(row.baseline_token or "", baseline_token):
        raise Problem(409, "sync_baseline_required", "Build and acknowledge this device's baseline before uploading.")
    return row


def root_dict(row):
    return {key: getattr(row, key) for key in (
        "id", "revision", "project_id", "device_id", "root_fingerprint", "writer_id", "status",
        "accepted_cursor", "baseline_ready", "exclusions"
    )}


def register(ctx, data):
    ctx.require("project.edit", data.project_id)
    if not getattr(ctx.actor, "device_id", None):
        raise Problem(403, "device_required", "Directory pairing requires an authenticated device.")
    existing = ctx.db.scalar(select(SyncRoot).where(
        SyncRoot.device_id == ctx.actor.device_id, SyncRoot.root_fingerprint == data.root_fingerprint,
        SyncRoot.status == "active"
    ).with_for_update())
    if existing:
        raise Problem(409, "directory_already_paired", "This directory already has one authoritative writer.")
    row = SyncRoot(project_id=data.project_id, owner_id=ctx.actor.id, device_id=ctx.actor.device_id,
                   root_fingerprint=data.root_fingerprint, writer_id=data.writer_id,
                   status="active", exclusions=data.exclusions)
    ctx.db.add(row)
    ctx.db.flush()
    ctx.audit("sync.root_registered", row.project_id, row.id)
    return root_dict(row)


def baseline(ctx, root_id):
    from fde.assets.service import list_project_versions

    root = get_root(ctx.db, ctx.actor, root_id, lock=True)
    ctx.version(root)
    cursor = _cursor(ctx.db, root.project_id, lock=True)
    snapshot = Baseline(id=new_id(), root_id=root.id, position=cursor.position,
                        token=secrets.token_urlsafe(32), expires_at=utcnow() + timedelta(hours=1),
                        entries=jsonable_encoder(list_project_versions(ctx.db, ctx.actor, root.project_id)))
    ctx.db.add(snapshot)
    root.baseline_token, root.baseline_ready = snapshot.token, False
    root.revision += 1
    ctx.db.flush()
    return {"snapshot_id": snapshot.id, "baseline_token": snapshot.token, "cursor": snapshot.position,
            "expires_at": snapshot.expires_at, "root_revision": root.revision,
            **baseline_page(ctx.db, ctx.actor, root_id, snapshot.id)}


def baseline_page(db, actor, root_id, snapshot_id, after=None, limit=100):
    get_root(db, actor, root_id)
    snapshot = db.get(Baseline, snapshot_id)
    if snapshot is None or snapshot.root_id != root_id:
        raise Problem(404, "baseline_not_found", "Baseline not found.")
    if snapshot.expires_at <= utcnow():
        raise Problem(410, "baseline_expired", "Request a new baseline.")
    rows = [row for row in snapshot.entries if after is None or row["id"] > after]
    return {"items": rows[:limit], "next_cursor": rows[limit - 1]["id"] if len(rows) > limit else None}


def acknowledge(ctx, root_id, data):
    root = get_root(ctx.db, ctx.actor, root_id, lock=True)
    ctx.version(root)
    snapshot = ctx.db.get(Baseline, data.snapshot_id)
    if (snapshot is None or snapshot.root_id != root.id or snapshot.expires_at <= utcnow()
            or snapshot.token != root.baseline_token or not secrets.compare_digest(snapshot.token, data.baseline_token)):
        raise Problem(409, "baseline_mismatch", "This baseline is no longer current.")
    cursor = _cursor(ctx.db, root.project_id)
    if snapshot.position < cursor.minimum_cursor:
        raise Problem(410, "sync_cursor_expired", "A newer baseline is required.")
    root.accepted_cursor, root.baseline_ready = snapshot.position, True
    root.revision += 1
    return root_dict(root)


def advance_cursor(ctx, root_id, data):
    root = validate_writer(ctx.db, ctx.actor, root_id, data.baseline_token, data.cursor)
    ctx.version(root)
    if data.cursor < root.accepted_cursor:
        raise Problem(409, "sync_cursor_regression", "A device cannot acknowledge an earlier cursor.")
    root.accepted_cursor = data.cursor
    root.revision += 1
    return root_dict(root)


def operation(ctx, root_id, data):
    root = validate_writer(ctx.db, ctx.actor, root_id, data.baseline_token, data.cursor)
    if data.asset_id:
        from fde.assets.service import get_asset
        asset = get_asset(ctx.db, ctx.actor, data.asset_id, allow_deleted=True)
        if asset["project_id"] != root.project_id or asset["audience"] != "internal":
            raise Problem(403, "sync_asset_scope", "The asset is outside this root's project scope.")
    existing = ctx.db.scalar(select(SyncOperation).where(SyncOperation.root_id == root.id, SyncOperation.operation_key == data.operation_key))
    if existing:
        if existing.kind != data.kind or existing.asset_id != data.asset_id or existing.detail != data.detail:
            raise Problem(409, "sync_operation_reused", "The operation key already identifies different content.")
        return {"id": existing.id, "state": existing.state, "revision": existing.revision}
    row = SyncOperation(root_id=root.id, operation_key=data.operation_key, asset_id=data.asset_id,
                        kind=data.kind, state="discovered", detail=data.detail)
    ctx.db.add(row)
    ctx.db.flush()
    return {"id": row.id, "state": row.state, "revision": row.revision}


def prune_changes(db, project_id, *, before=None):
    cursor = _cursor(db, project_id, lock=True)
    cutoff = before or utcnow() - timedelta(days=RETENTION_DAYS)
    old = db.scalars(select(Change).where(Change.project_id == project_id, Change.created_at < cutoff).order_by(Change.position)).all()
    if old:
        cursor.minimum_cursor = max(cursor.minimum_cursor, old[-1].position)
        db.execute(delete(Change).where(Change.project_id == project_id, Change.position <= cursor.minimum_cursor))
    db.execute(delete(Tombstone).where(Tombstone.project_id == project_id, Tombstone.expires_at <= utcnow()))
    return {"minimum_cursor": cursor.minimum_cursor}


def prune_all(db, *, after=None, limit=100):
    if not 1 <= limit <= 100:
        raise ValueError("limit must be 1..100")
    stmt = select(ProjectCursor).order_by(ProjectCursor.id).limit(limit + 1)
    if after:
        stmt = stmt.where(ProjectCursor.id > after)
    rows = db.scalars(stmt).all()
    items = [{"project_id": row.project_id, **prune_changes(db, row.project_id)} for row in rows[:limit]]
    return {"items": items, "next_cursor": rows[limit - 1].id if len(rows) > limit else None}

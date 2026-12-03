"""Owner-only cloud history helpers shared by snapshots, turns and artifacts."""
import hashlib
from datetime import datetime

from sqlalchemy import select, text
from sqlalchemy.orm import defer

from fde.assets.service import get_version
from fde.core.api import serialize
from fde.core.errors import Problem
from fde.execution.models import AgentSession, AgentTurn, Artifact
from fde.execution.responses import AgentSessionOutput

SUMMARY_FIELDS = list(AgentSessionOutput.model_fields)


def summary(row):
    return serialize(row, SUMMARY_FIELDS)


def lock_session(db, identifier):
    # Covers first insertion and all source-device writes, including legacy snapshots.
    lock = int(hashlib.sha256(("agent-session:" + identifier).encode()).hexdigest()[:16], 16) - (1 << 63)
    db.execute(text("SELECT pg_advisory_xact_lock(:lock)"), {"lock": lock})


def authorize_session(ctx, row, action="private.read"):
    if row.owner_id != ctx.actor.id:
        raise Problem(404, "agent_session_not_found", "会话不存在或不可访问")
    ctx.require(action, row.project_id, audience="private", owner_id=row.owner_id)


def get_session(ctx, identifier, *, write=False, required=True):
    if write:
        lock_session(ctx.db, identifier)
    row = ctx.db.scalar(select(AgentSession).where(AgentSession.id == identifier)
                        .options(defer(AgentSession.messages)))
    if row is None:
        if required:
            raise Problem(404, "agent_session_not_found", "会话不存在或不可访问")
        return None
    authorize_session(ctx, row, "private.edit" if write else "private.read")
    if write and row.device_id != ctx.actor.device_id:
        raise Problem(403, "agent_source_device_required", "只有原设备可以更新这份会话副本")
    return row


def turn_output(row):
    return {"id": row.message_id, "sequence": row.sequence, "role": row.role,
            "text": row.text, "created_at": row.message_created_at, "final": row.final,
            "last_sync_sequence": row.last_sync_sequence}


def legacy_turn_output(message, sequence, sync_sequence):
    return {**message, "created_at": message.get("created_at"), "sequence": sequence,
            "final": False, "last_sync_sequence": sync_sequence}


def compatible_messages(ctx, row):
    """Old clients expect complete detail. New clients read bounded /turns pages."""
    if not row.incremental:
        return row.messages
    rows = ctx.db.execute(select(AgentTurn.message_id, AgentTurn.role, AgentTurn.text,
        AgentTurn.message_created_at).where(AgentTurn.session_id == row.id)
        .order_by(AgentTurn.sequence).execution_options(yield_per=100))
    return [{"id": identifier, "role": role, "text": body, "created_at": created}
            for identifier, role, body, created in rows]


def turn_page(ctx, row, after=0, limit=50):
    if row.incremental:
        turns = list(ctx.db.scalars(select(AgentTurn).where(
            AgentTurn.session_id == row.id, AgentTurn.sequence > after)
            .order_by(AgentTurn.sequence).limit(limit + 1)))
        items = [turn_output(turn) for turn in turns[:limit]]
        more = len(turns) > limit
    else:
        # Slice JSONB in PostgreSQL: legacy callers can page without receiving the full copy.
        records = ctx.db.execute(text("""
            SELECT entry.message, entry.ordinal
            FROM execution.agent_sessions s,
                 jsonb_array_elements(s.messages) WITH ORDINALITY AS entry(message, ordinal)
            WHERE s.id = :id AND entry.ordinal > :after
            ORDER BY entry.ordinal LIMIT :limit
        """), {"id": row.id, "after": after, "limit": limit + 1}).all()
        items = [legacy_turn_output(message, ordinal, row.sync_sequence)
                 for message, ordinal in records[:limit]]
        more = len(records) > limit
    return {"items": items, "next_cursor": str(items[-1]["sequence"]) if more else None}


def source_message(ctx, row, message_id):
    if row.incremental:
        message = ctx.db.get(AgentTurn, (row.id, message_id))
        if message is not None:
            return turn_output(message)
    else:
        record = ctx.db.execute(text("""
            SELECT entry.message, entry.ordinal
            FROM execution.agent_sessions s,
                 jsonb_array_elements(s.messages) WITH ORDINALITY AS entry(message, ordinal)
            WHERE s.id = :id AND entry.message->>'id' = :message_id
            LIMIT 1
        """), {"id": row.id, "message_id": message_id}).first()
        if record:
            return legacy_turn_output(record.message, record.ordinal, row.sync_sequence)
    raise Problem(404, "agent_message_not_found", "来源消息不存在或不可访问")


def promote_snapshot(db, row):
    # One-time conversion under the shared lock; all later writes touch only changed messages.
    for sequence, message in enumerate(row.messages, 1):
        created_at = message.get("created_at")
        db.add(AgentTurn(session_id=row.id, message_id=message["id"], sequence=sequence,
            role=message["role"], text=message["text"], final=False,
            message_created_at=datetime.fromisoformat(created_at) if created_at else None,
            last_sync_sequence=row.sync_sequence))
    row.messages = []
    row.incremental = True
    db.flush()


def reassign_session_project(ctx, row, target_project_id: str | None) -> int:
    """Atomically reassign a private session and its compatible private artifacts to a project."""
    ctx.require("private.edit", target_project_id, audience="private", owner_id=row.owner_id)
    if row.project_id == target_project_id:
        return 0
    artifacts = list(ctx.db.scalars(
        select(Artifact).where(Artifact.session_id == row.id, Artifact.owner_id == row.owner_id)
    ))
    for artifact in artifacts:
        if artifact.asset_version_id:
            version = get_version(ctx.db, ctx.actor, artifact.asset_version_id)
            if version["project_id"] != target_project_id:
                raise Problem(
                    409,
                    "artifact_asset_project_conflict",
                    "该会话包含已引用其他项目资产版本的产物，请先处理产物引用后再重归属",
                )
    for artifact in artifacts:
        artifact.project_id = target_project_id
        artifact.revision += 1
    row.project_id = target_project_id
    ctx.db.flush()
    return len(artifacts)

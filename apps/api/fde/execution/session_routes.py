"""Cloud history is a private copy; CLI execution remains on its source Mac."""
import hashlib
import json
from typing import Literal
from uuid import UUID

from fastapi import Depends, Query
from pydantic import AwareDatetime, Field, model_validator
from sqlalchemy import or_, select, tuple_
from sqlalchemy.orm import defer

from fde.access.service import filter_projects
from fde.core.api import (
    AGENT_SNAPSHOT_MAX_BYTES,
    Context,
    Router,
    Schema,
    get_context,
    permission,
)
from fde.core.errors import Problem
from fde.core.responses import Page
from fde.execution.models import AgentSession
from fde.execution.responses import AgentSessionDetailOutput, AgentSessionOutput
from fde.execution.session_service import (
    authorize_session,
    get_session,
    lock_session,
    reassign_session_project,
    summary,
    turn_page,
)

router = Router(tags=["execution"])


class AgentSessionMessageInput(Schema):
    id: str = Field(min_length=1, max_length=200)
    role: Literal["user", "assistant", "tool", "error", "system"]
    text: str = Field(max_length=100_000)
    created_at: AwareDatetime | None = None


class AgentSessionMetadataInput(Schema):
    title: str = Field(min_length=1, max_length=300)
    agent: Literal["claude", "codex", "antigravity", "dsh", "pi"]
    workspace_label: str = Field(max_length=200)
    project_id: UUID | None = None
    state: str = Field(min_length=1, max_length=40)
    archived: bool = False
    role_name: str | None = Field(default=None, max_length=200)
    model: str | None = Field(default=None, max_length=200)
    effort: str | None = Field(default=None, max_length=100)


class AgentSessionSnapshotInput(AgentSessionMetadataInput):
    sync_sequence: int = Field(ge=1, le=2**63 - 1)
    local_updated_at: AwareDatetime
    messages: list[AgentSessionMessageInput] = Field(max_length=10_000)

    @model_validator(mode="after")
    def unique_messages(self):
        if len({message.id for message in self.messages}) != len(self.messages):
            raise ValueError("Message IDs must be unique within a conversation")
        return self


class AgentSessionAssignmentInput(Schema):
    project_id: UUID | None = None


@router.post("/v1/agent-sessions/{session_id}/assign", response_model=AgentSessionOutput,
             openapi_extra=permission("private.edit", "agent_session"))
def assign_session(session_id: UUID, data: AgentSessionAssignmentInput,
                   ctx: Context = Depends(get_context)):
    identifier = str(session_id)
    lock_session(ctx.db, identifier)
    row = get_session(ctx, identifier)
    authorize_session(ctx, row, "private.edit")
    if ctx.request.headers.get("if-match") is not None:
        ctx.version(row)
    target_project_id = str(data.project_id) if data.project_id else None
    previous_project_id = row.project_id
    updated_artifacts = reassign_session_project(ctx, row, target_project_id)
    if target_project_id != previous_project_id:
        row.revision += 1
        ctx.db.flush()
        metadata = {"previous_project_id": previous_project_id, "project_id": target_project_id,
                    "updated_artifacts": updated_artifacts}
        ctx.audit("agent_session.assigned", row.project_id, row.id, metadata)
        ctx.emit("agent_session.assigned", row.project_id, row.id, row.revision,
                 audience="private", owner_id=row.owner_id, participants=[row.owner_id],
                 payload=metadata)
    return summary(row)


@router.put("/v1/agent-sessions/{session_id}/snapshot", response_model=AgentSessionOutput,
    openapi_extra={**permission("private.edit", "agent_session"), "x-device-only": True,
                   "x-max-request-bytes": AGENT_SNAPSHOT_MAX_BYTES})
def save_snapshot(session_id: UUID, data: AgentSessionSnapshotInput,
                  ctx: Context = Depends(get_context)):
    identifier = str(session_id)
    # Serializes the first insert too, including requests with different retry keys.
    lock_session(ctx.db, identifier)
    row = ctx.db.get(AgentSession, identifier)
    payload = data.model_dump(mode="json")
    fingerprint = hashlib.sha256(json.dumps(payload, sort_keys=True, ensure_ascii=False,
                                            separators=(",", ":")).encode()).hexdigest()
    if row:
        authorize_session(ctx, row, "private.edit")
        if row.device_id != ctx.actor.device_id:
            raise Problem(403, "agent_source_device_required", "只有原设备可以更新这份会话副本")
        if row.incremental:
            raise Problem(409, "agent_incremental_required", "会话已转为增量同步，不能再写入整包快照")
        if data.sync_sequence < row.sync_sequence:
            return summary(row)
        if data.sync_sequence == row.sync_sequence:
            if fingerprint != row.snapshot_hash:
                raise Problem(409, "agent_snapshot_conflict", "相同同步序号对应了不同内容，请保留本机副本并处理冲突")
            return summary(row)
        if data.agent != row.agent:
            raise Problem(409, "agent_framework_changed", "已有会话不能变更执行框架")
        if payload["project_id"] != row.project_id:
            reassign_session_project(ctx, row, payload["project_id"])
        old_ids = [(message["id"], message["role"]) for message in row.messages]
        new_ids = [(message.id, message.role) for message in data.messages]
        if new_ids[:len(old_ids)] != old_ids:
            raise Problem(409, "agent_history_truncated", "会话副本缺少已有消息，请保留历史后再同步")
    ctx.require("private.edit", payload["project_id"], owner_id=ctx.actor.id)
    if row:
        for key, value in payload.items():
            setattr(row, key, value)
        row.local_updated_at = data.local_updated_at
        row.revision += 1
        row.snapshot_hash = fingerprint
    else:
        payload["local_updated_at"] = data.local_updated_at
        row = AgentSession(id=identifier, owner_id=ctx.actor.id, device_id=ctx.actor.device_id,
                           snapshot_hash=fingerprint, **payload)
        ctx.db.add(row)
    row.message_count = len(data.messages)
    ctx.db.flush()
    # Store metadata only in audit; conversation content remains in its private resource.
    ctx.audit("agent_session.synced", row.project_id, row.id,
              {"sync_sequence": row.sync_sequence, "message_count": len(row.messages)})
    return summary(row)


@router.get("/v1/agent-sessions", response_model=Page[AgentSessionOutput],
            openapi_extra=permission("private.read", "agent_session"))
def sessions(include_archived: bool = False, after: UUID | None = None,
             limit: int = Query(50, ge=1, le=100), ctx: Context = Depends(get_context)):
    ctx.require("private.read", owner_id=ctx.actor.id)
    query = select(AgentSession).where(AgentSession.owner_id == ctx.actor.id,
        or_(AgentSession.project_id.is_(None),
            AgentSession.project_id.in_(filter_projects(ctx.db, ctx.actor))))
    if not include_archived:
        query = query.where(AgentSession.archived.is_(False))
    if after:
        cursor = ctx.get(AgentSession, str(after))
        authorize_session(ctx, cursor)
        query = query.where(tuple_(AgentSession.created_at, AgentSession.id)
                            < tuple_(cursor.created_at, cursor.id))
    rows = list(ctx.db.scalars(query.options(defer(AgentSession.messages)).order_by(
        AgentSession.created_at.desc(), AgentSession.id.desc()).limit(limit + 1)))
    # Rows are bounded. Only summary fields are returned, never conversation contents.
    return {"items": [summary(row) for row in rows[:limit]],
            "next_cursor": rows[limit - 1].id if len(rows) > limit else None}


@router.get("/v1/agent-sessions/{session_id}", response_model=AgentSessionDetailOutput,
            openapi_extra=permission("private.read", "agent_session"))
def session(session_id: UUID, limit: int | None = Query(None, ge=1, le=100),
            ctx: Context = Depends(get_context)):
    row = get_session(ctx, str(session_id))
    if limit is None:
        from fde.execution.session_service import compatible_messages
        return {**summary(row), "messages": compatible_messages(ctx, row), "next_cursor": None}
    if row.incremental:
        page = turn_page(ctx, row, limit=limit)
        fields = ("id", "role", "text", "created_at")
        return {**summary(row), "messages": [{key: item[key] for key in fields}
                for item in page["items"]], "next_cursor": page["next_cursor"]}
    return {**summary(row), "messages": row.messages, "next_cursor": None}

"""Bounded message synchronization; one request contains only the changed messages."""
import hashlib
import json
from typing import Literal
from uuid import UUID

from fastapi import Depends, Query
from pydantic import AwareDatetime, Field, model_validator
from sqlalchemy import select

from fde.core.api import Context, Router, Schema, get_context, permission
from fde.core.errors import Problem
from fde.core.responses import Page
from fde.execution.models import AgentSession, AgentTurn, AgentTurnReceipt
from fde.execution.responses import AgentTurnOutput, AgentTurnSyncOutput
from fde.execution.session_routes import AgentSessionMetadataInput
from fde.execution.session_service import (
    get_session,
    promote_snapshot,
    reassign_session_project,
    source_message,
    summary,
    turn_page,
)

router = Router(tags=["execution"])
MAX_MESSAGE_CHARACTERS = 1_000_000


class AgentTurnInput(Schema):
    id: str = Field(min_length=1, max_length=200)
    role: Literal["user", "assistant", "tool", "error", "system"]
    text: str = Field(max_length=MAX_MESSAGE_CHARACTERS)
    operation: Literal["append", "replace"] = "replace"
    created_at: AwareDatetime | None = None
    final: bool = False


class AgentTurnsInput(Schema):
    sync_sequence: int = Field(ge=1, le=2**63 - 1)
    local_updated_at: AwareDatetime
    session: AgentSessionMetadataInput | None = None
    messages: list[AgentTurnInput] = Field(default_factory=list, max_length=100)

    @model_validator(mode="after")
    def unique_messages(self):
        if not self.messages and self.session is None:
            raise ValueError("Include messages or session metadata")
        if len({message.id for message in self.messages}) != len(self.messages):
            raise ValueError("Message IDs must be unique within one batch")
        return self


@router.post("/v1/agent-sessions/{session_id}/turns", response_model=AgentTurnSyncOutput,
    openapi_extra={**permission("private.edit", "agent_session"), "x-device-only": True})
def save_turns(session_id: UUID, data: AgentTurnsInput, ctx: Context = Depends(get_context)):
    identifier = str(session_id)
    row = get_session(ctx, identifier, write=True, required=False)
    payload = data.model_dump(mode="json")
    fingerprint = hashlib.sha256(json.dumps(payload, sort_keys=True, ensure_ascii=False,
        separators=(",", ":")).encode()).hexdigest()
    if row:
        receipt = ctx.db.get(AgentTurnReceipt, (identifier, data.sync_sequence))
        if receipt:
            if receipt.request_hash != fingerprint:
                raise Problem(409, "agent_turn_conflict", "相同同步序号对应了不同内容")
            return receipt.result
        expected = row.sync_sequence + 1
    else:
        expected = 1
    if data.sync_sequence != expected:
        raise Problem(409, "agent_turn_sequence", "请按连续同步序号发送或重试原批次",
                      expected_sync_sequence=expected)
    if row is None:
        if data.session is None:
            raise Problem(422, "agent_session_metadata_required", "首次增量同步必须提供会话信息")
        metadata = data.session.model_dump(mode="json")
        ctx.require("private.edit", metadata["project_id"], audience="private", owner_id=ctx.actor.id)
        row = AgentSession(id=identifier, owner_id=ctx.actor.id, device_id=ctx.actor.device_id,
            **metadata, messages=[], message_count=0, incremental=True,
            local_updated_at=data.local_updated_at, sync_sequence=0, snapshot_hash="")
        ctx.db.add(row)
        ctx.db.flush()
    else:
        if data.session:
            metadata = data.session.model_dump(mode="json")
            if data.session.agent != row.agent:
                raise Problem(409, "agent_session_source_changed", "增量会话不能变更执行框架")
            if metadata["project_id"] != row.project_id:
                reassign_session_project(ctx, row, metadata["project_id"])
            for key, value in metadata.items():
                if key != "project_id":
                    setattr(row, key, value)
        if not row.incremental:
            promote_snapshot(ctx.db, row)
        row.revision += 1
    existing = {message.message_id: message for message in ctx.db.scalars(select(AgentTurn).where(
        AgentTurn.session_id == identifier,
        AgentTurn.message_id.in_([incoming.id for incoming in data.messages])))}
    for incoming in data.messages:
        message = existing.get(incoming.id)
        if message is None:
            row.message_count += 1
            message = AgentTurn(session_id=identifier, message_id=incoming.id,
                sequence=row.message_count, role=incoming.role, text=incoming.text,
                final=incoming.final, message_created_at=incoming.created_at,
                last_sync_sequence=data.sync_sequence)
            ctx.db.add(message)
            continue
        if (message.role != incoming.role or (incoming.created_at is not None
                and message.message_created_at != incoming.created_at)):
            raise Problem(409, "agent_message_identity_changed", "已有消息不能变更角色或创建时间")
        updated = message.text + incoming.text if incoming.operation == "append" else incoming.text
        if not updated.startswith(message.text):
            raise Problem(409, "agent_history_truncated", "流式同步不能截断或覆写已有正文")
        if message.final and (updated != message.text or not incoming.final):
            raise Problem(409, "agent_message_final", "已完成的消息不能继续修改")
        if len(updated) > MAX_MESSAGE_CHARACTERS:
            raise Problem(422, "agent_message_too_large", "单条消息过大，请使用新的消息 ID 继续记录")
        message.text, message.final = updated, incoming.final
        message.last_sync_sequence = data.sync_sequence
    row.sync_sequence = data.sync_sequence
    row.local_updated_at = max(row.local_updated_at, data.local_updated_at)
    ctx.db.flush()
    message_ids = [message.id for message in data.messages]
    result = {"session": summary(row), "accepted_sync_sequence": data.sync_sequence,
              "message_ids": message_ids}
    ctx.db.add(AgentTurnReceipt(session_id=identifier, sync_sequence=data.sync_sequence,
                               request_hash=fingerprint, result=result))
    metadata = {"sync_sequence": row.sync_sequence, "message_ids": message_ids,
                "message_count": row.message_count}
    ctx.audit("agent_session.turns_synced", row.project_id, row.id, metadata)
    ctx.emit("agent_session.turns_synced", row.project_id, row.id, row.revision,
             audience="private", owner_id=row.owner_id, participants=[row.owner_id], payload=metadata)
    return result


@router.get("/v1/agent-sessions/{session_id}/turns", response_model=Page[AgentTurnOutput],
            openapi_extra=permission("private.read", "agent_session"))
def turns(session_id: UUID, after: int = Query(0, ge=0, le=2**63 - 1),
          limit: int = Query(50, ge=1, le=100), ctx: Context = Depends(get_context)):
    return turn_page(ctx, get_session(ctx, str(session_id)), after=after, limit=limit)


@router.get("/v1/agent-sessions/{session_id}/turns/{message_id:path}",
            response_model=AgentTurnOutput, openapi_extra=permission("private.read", "agent_session"))
def turn(session_id: UUID, message_id: str, ctx: Context = Depends(get_context)):
    return source_message(ctx, get_session(ctx, str(session_id)), message_id)

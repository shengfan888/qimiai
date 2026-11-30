from datetime import datetime

from sqlalchemy import BigInteger, Boolean, DateTime, ForeignKey, String, Text, UniqueConstraint
from sqlalchemy.dialects.postgresql import JSONB
from sqlalchemy.orm import Mapped, mapped_column

from fde.core.db import Base, Entity


class AgentSession(Entity, Base):
    """A private, source-device-owned copy of a local structured conversation."""
    __tablename__ = "agent_sessions"
    __table_args__ = {"schema": "execution"}
    owner_id: Mapped[str] = mapped_column(String(36), index=True)
    device_id: Mapped[str] = mapped_column(String(36))
    project_id: Mapped[str | None] = mapped_column(String(36), index=True)
    title: Mapped[str] = mapped_column(String(300))
    agent: Mapped[str] = mapped_column(String(30))
    workspace_label: Mapped[str] = mapped_column(String(200))
    state: Mapped[str] = mapped_column(String(40))
    archived: Mapped[bool] = mapped_column(Boolean, default=False)
    role_name: Mapped[str | None] = mapped_column(String(200))
    model: Mapped[str | None] = mapped_column(String(200))
    effort: Mapped[str | None] = mapped_column(String(100))
    local_updated_at: Mapped[datetime] = mapped_column(DateTime(timezone=True))
    sync_sequence: Mapped[int] = mapped_column(BigInteger)
    snapshot_hash: Mapped[str] = mapped_column(String(64))
    message_count: Mapped[int]
    messages: Mapped[list] = mapped_column(JSONB)
    incremental: Mapped[bool] = mapped_column(Boolean, default=False, server_default="false")


class AgentTurn(Base):
    """One stable message; streaming updates never rewrite the conversation history."""
    __tablename__ = "agent_turns"
    __table_args__ = (
        UniqueConstraint("session_id", "sequence", name="agent_turn_sequence"),
        {"schema": "execution"},
    )
    session_id: Mapped[str] = mapped_column(
        ForeignKey("execution.agent_sessions.id"), primary_key=True)
    message_id: Mapped[str] = mapped_column(String(200), primary_key=True)
    sequence: Mapped[int] = mapped_column(BigInteger)
    role: Mapped[str] = mapped_column(String(20))
    text: Mapped[str] = mapped_column(Text)
    final: Mapped[bool] = mapped_column(Boolean, default=False)
    message_created_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True))
    last_sync_sequence: Mapped[int] = mapped_column(BigInteger)


class AgentTurnReceipt(Base):
    """Durable batch fingerprints outlive the ordinary idempotency response cache."""
    __tablename__ = "agent_turn_receipts"
    __table_args__ = {"schema": "execution"}
    session_id: Mapped[str] = mapped_column(
        ForeignKey("execution.agent_sessions.id"), primary_key=True)
    sync_sequence: Mapped[int] = mapped_column(BigInteger, primary_key=True)
    request_hash: Mapped[str] = mapped_column(String(64))
    result: Mapped[dict] = mapped_column(JSONB)


class Artifact(Entity, Base):
    """A private editable handoff card with immutable source references."""
    __tablename__ = "artifacts"
    __table_args__ = {"schema": "execution"}
    owner_id: Mapped[str] = mapped_column(String(36), index=True)
    project_id: Mapped[str | None] = mapped_column(String(36), index=True)
    session_id: Mapped[str] = mapped_column(ForeignKey("execution.agent_sessions.id"), index=True)
    message_id: Mapped[str] = mapped_column(String(200))
    title: Mapped[str] = mapped_column(String(300))
    kind: Mapped[str] = mapped_column(String(30))
    audience: Mapped[str] = mapped_column(String(20), default="private")
    asset_version_id: Mapped[str | None] = mapped_column(String(36))
    preview_url: Mapped[str | None] = mapped_column(String(2048))
    content: Mapped[str | None] = mapped_column(Text)


class ProviderIdentityLink(Entity, Base):
    __tablename__ = "identities"
    __table_args__ = (UniqueConstraint("owner_id", "provider", "device_id"), {"schema": "execution"})
    owner_id: Mapped[str] = mapped_column(String(36))
    device_id: Mapped[str] = mapped_column(String(36))
    provider: Mapped[str] = mapped_column(String(30))
    account: Mapped[str] = mapped_column(String(200))
    team: Mapped[str] = mapped_column(String(200))
    profile: Mapped[str] = mapped_column(String(100))
    cli_version: Mapped[str] = mapped_column(String(100))
    executable_sha256: Mapped[str] = mapped_column(String(64))
    capabilities: Mapped[list] = mapped_column(JSONB)
    verified_at: Mapped[datetime] = mapped_column(DateTime(timezone=True))
    active: Mapped[bool] = mapped_column(Boolean, default=True)


class WorkspaceBinding(Entity, Base):
    __tablename__ = "bindings"
    __table_args__ = {"schema": "execution"}
    project_id: Mapped[str] = mapped_column(String(36), index=True)
    owner_id: Mapped[str] = mapped_column(String(36))
    provider: Mapped[str] = mapped_column(String(30))
    computer: Mapped[str] = mapped_column(String(200))
    workspace: Mapped[str] = mapped_column(String(200))
    profile: Mapped[str] = mapped_column(String(100))
    team: Mapped[str] = mapped_column(String(200))
    repository_remote: Mapped[str] = mapped_column(String(500))
    repository_id: Mapped[str] = mapped_column(String(200))
    terminal_isolation: Mapped[bool] = mapped_column(Boolean, default=False)
    active: Mapped[bool] = mapped_column(Boolean, default=True)


class ExecutionRun(Entity, Base):
    __tablename__ = "runs"
    __table_args__ = {"schema": "execution"}
    project_id: Mapped[str] = mapped_column(String(36), index=True)
    task_id: Mapped[str] = mapped_column(String(36), index=True)
    owner_id: Mapped[str] = mapped_column(String(36))
    device_id: Mapped[str] = mapped_column(String(36))
    binding_id: Mapped[str] = mapped_column(String(36))
    provider: Mapped[str] = mapped_column(String(30))
    agent: Mapped[str] = mapped_column(String(30))
    state: Mapped[str] = mapped_column(String(30), default="pending_start")
    terminal_id: Mapped[str | None] = mapped_column(String(200))
    branch: Mapped[str] = mapped_column(String(200))
    expires_at: Mapped[datetime] = mapped_column(DateTime(timezone=True))
    last_observed_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True))
    needs_confirmation: Mapped[bool] = mapped_column(Boolean, default=False)
    generation: Mapped[int]


class ExecutionEvent(Entity, Base):
    __tablename__ = "events"
    __table_args__ = {"schema": "execution"}
    run_id: Mapped[str] = mapped_column(String(36), index=True)
    state: Mapped[str] = mapped_column(String(30))
    metadata_: Mapped[dict] = mapped_column("metadata", JSONB)


class CodeLink(Entity, Base):
    __tablename__ = "code_links"
    __table_args__ = (UniqueConstraint("binding_id", "commit_sha"), {"schema": "execution"})
    project_id: Mapped[str] = mapped_column(String(36), index=True)
    binding_id: Mapped[str] = mapped_column(String(36))
    task_id: Mapped[str | None] = mapped_column(String(36))
    commit_sha: Mapped[str] = mapped_column(String(64))
    branch: Mapped[str | None] = mapped_column(String(200))
    pull_request: Mapped[int | None]
    state: Mapped[str] = mapped_column(String(20), default="unclaimed")


class WebhookReceipt(Base):
    __tablename__ = "webhook_receipts"
    __table_args__ = {"schema": "execution"}
    delivery_id: Mapped[str] = mapped_column(String(200), primary_key=True)
    request_hash: Mapped[str] = mapped_column(String(64))
    result: Mapped[dict] = mapped_column(JSONB)

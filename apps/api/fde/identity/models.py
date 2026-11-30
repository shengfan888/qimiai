from datetime import datetime

from sqlalchemy import BigInteger, Boolean, DateTime, LargeBinary, String, UniqueConstraint
from sqlalchemy.dialects.postgresql import JSONB
from sqlalchemy.orm import Mapped, mapped_column

from fde.core.db import Base, Entity


class Principal(Entity, Base):
    __tablename__ = "principals"
    __table_args__ = (UniqueConstraint("issuer", "subject"), {"schema": "identity"})
    issuer: Mapped[str] = mapped_column(String(500))
    subject: Mapped[str] = mapped_column(String(500))
    email: Mapped[str] = mapped_column(String(320))
    email_verified: Mapped[bool] = mapped_column(Boolean, default=False)
    display_name: Mapped[str] = mapped_column(String(200))
    kind: Mapped[str] = mapped_column(String(20))
    is_admin: Mapped[bool] = mapped_column(Boolean, default=False)
    active: Mapped[bool] = mapped_column(Boolean, default=True)


class Session(Entity, Base):
    __tablename__ = "sessions"
    __table_args__ = {"schema": "identity"}
    principal_id: Mapped[str] = mapped_column(String(36), index=True)
    token_hash: Mapped[str] = mapped_column(String(64), unique=True)
    csrf_hash: Mapped[str] = mapped_column(String(64))
    surface: Mapped[str] = mapped_column(String(20))
    expires_at: Mapped[datetime] = mapped_column(DateTime(timezone=True))
    revoked: Mapped[bool] = mapped_column(Boolean, default=False)
    admin_unlocked_until: Mapped[datetime | None] = mapped_column(DateTime(timezone=True))
    admin_reauth_state_hash: Mapped[str | None] = mapped_column(String(64))


class Device(Entity, Base):
    __tablename__ = "devices"
    __table_args__ = {"schema": "identity"}
    principal_id: Mapped[str] = mapped_column(String(36), index=True)
    name: Mapped[str] = mapped_column(String(100))
    token_hash: Mapped[str] = mapped_column(String(64), unique=True)
    expires_at: Mapped[datetime] = mapped_column(DateTime(timezone=True))
    revoked: Mapped[bool] = mapped_column(Boolean, default=False)
    last_seen_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True))


class DeviceTelemetry(Entity, Base):
    __tablename__ = "device_telemetry"
    __table_args__ = (UniqueConstraint("device_id"), {"schema": "identity"})
    device_id: Mapped[str] = mapped_column(String(36))
    received_at: Mapped[datetime] = mapped_column(DateTime(timezone=True))
    agent_running: Mapped[bool] = mapped_column(Boolean)
    pending_operations: Mapped[int] = mapped_column(BigInteger)
    sync_conflict_count: Mapped[int | None] = mapped_column(BigInteger)
    oldest_pending_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True))
    disk_available_bytes: Mapped[int | None] = mapped_column(BigInteger)
    recording_state: Mapped[str] = mapped_column(String(20))
    recording_tracks: Mapped[list] = mapped_column(JSONB)
    pending_recording_duration_ms: Mapped[int | None] = mapped_column(BigInteger)


class LoginState(Entity, Base):
    __tablename__ = "login_states"
    __table_args__ = {"schema": "identity"}
    state_hash: Mapped[str] = mapped_column(String(64), unique=True)
    browser_hash: Mapped[str] = mapped_column(String(64))
    nonce: Mapped[str] = mapped_column(String(128))
    verifier: Mapped[str] = mapped_column(String(128))
    surface: Mapped[str] = mapped_column(String(20))
    expires_at: Mapped[datetime] = mapped_column(DateTime(timezone=True))
    purpose: Mapped[str] = mapped_column(String(20), default="login")
    reauth_session_id: Mapped[str | None] = mapped_column(String(36))
    reauth_principal_id: Mapped[str | None] = mapped_column(String(36))
    native_state: Mapped[str | None] = mapped_column(String(128))
    native_challenge: Mapped[str | None] = mapped_column(String(43))
    native_device_name: Mapped[str | None] = mapped_column(String(100))


class NativeLoginGrant(Entity, Base):
    __tablename__ = "native_login_grants"
    __table_args__ = {"schema": "identity"}
    principal_id: Mapped[str] = mapped_column(String(36), index=True)
    code_hash: Mapped[str] = mapped_column(String(64), unique=True)
    challenge: Mapped[str] = mapped_column(String(43))
    device_name: Mapped[str] = mapped_column(String(100))
    expires_at: Mapped[datetime] = mapped_column(DateTime(timezone=True))
    consumed: Mapped[bool] = mapped_column(Boolean, default=False)


class Invitation(Entity, Base):
    __tablename__ = "invitations"
    __table_args__ = {"schema": "identity"}
    email: Mapped[str] = mapped_column(String(320))
    project_id: Mapped[str] = mapped_column(String(36), index=True)
    role: Mapped[str] = mapped_column(String(40))
    token_hash: Mapped[str] = mapped_column(String(64), unique=True)
    expires_at: Mapped[datetime] = mapped_column(DateTime(timezone=True))
    accepted_by: Mapped[str | None] = mapped_column(String(36))


class Handoff(Entity, Base):
    __tablename__ = "handoffs"
    __table_args__ = {"schema": "identity"}
    principal_id: Mapped[str] = mapped_column(String(36))
    token_hash: Mapped[str] = mapped_column(String(64), unique=True)
    device_id: Mapped[str] = mapped_column(String(36))
    challenge: Mapped[str] = mapped_column(String(128))
    expires_at: Mapped[datetime] = mapped_column(DateTime(timezone=True))
    consumed: Mapped[bool] = mapped_column(Boolean, default=False)


class IdempotencyRecord(Base):
    __tablename__ = "idempotency"
    __table_args__ = {"schema": "identity"}
    scope: Mapped[str] = mapped_column(String(64), primary_key=True)
    request_hash: Mapped[str] = mapped_column(String(64))
    status: Mapped[int]
    encrypted_body: Mapped[bytes] = mapped_column(LargeBinary)
    guards: Mapped[list] = mapped_column(JSONB, default=list)
    policy_revisions: Mapped[dict] = mapped_column(JSONB, default=dict)
    asset_version_guards: Mapped[list] = mapped_column(JSONB, default=list)
    portal_version_guards: Mapped[list] = mapped_column(JSONB, default=list)
    message_guards: Mapped[dict] = mapped_column(JSONB, default=dict)
    invalidated: Mapped[bool] = mapped_column(Boolean, default=False)
    response_headers: Mapped[dict] = mapped_column(JSONB, default=dict)
    expires_at: Mapped[datetime] = mapped_column(DateTime(timezone=True))

from datetime import datetime

from sqlalchemy import Boolean, DateTime, Integer, String, UniqueConstraint
from sqlalchemy.dialects.postgresql import JSONB
from sqlalchemy.orm import Mapped, mapped_column

from fde.core.db import Base, Entity, utcnow


class RuntimeState(Base):
    __tablename__ = "runtime_state"
    __table_args__ = {"schema": "processing"}
    id: Mapped[int] = mapped_column(Integer, primary_key=True, default=1)
    generation: Mapped[int] = mapped_column(Integer, default=1)
    recovery_mode: Mapped[bool] = mapped_column(Boolean, default=False)


class Job(Entity, Base):
    __tablename__ = "jobs"
    __table_args__ = (UniqueConstraint("actor_id", "kind", "idempotency_key"),
                      {"schema": "processing"})
    kind: Mapped[str] = mapped_column(String(100))
    project_id: Mapped[str | None] = mapped_column(String(36), index=True)
    actor_id: Mapped[str] = mapped_column(String(36))
    queue: Mapped[str] = mapped_column(String(30), default="general", index=True)
    idempotency_key: Mapped[str] = mapped_column(String(200))
    payload: Mapped[dict] = mapped_column(JSONB)
    state: Mapped[str] = mapped_column(String(20), default="queued", index=True)
    attempts: Mapped[int] = mapped_column(Integer, default=0)
    max_attempts: Mapped[int] = mapped_column(Integer, default=5)
    available_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), default=utcnow)
    lease_token: Mapped[str | None] = mapped_column(String(36))
    lease_until: Mapped[datetime | None] = mapped_column(DateTime(timezone=True))
    generation: Mapped[int | None] = mapped_column(Integer)
    result: Mapped[dict | None] = mapped_column(JSONB)
    error_code: Mapped[str | None] = mapped_column(String(100))


class SideEffect(Entity, Base):
    __tablename__ = "side_effects"
    __table_args__ = (UniqueConstraint("provider", "key"), {"schema": "processing"})
    provider: Mapped[str] = mapped_column(String(100))
    key: Mapped[str] = mapped_column(String(200))
    state: Mapped[str] = mapped_column(String(30), default="pending")
    project_id: Mapped[str] = mapped_column(String(36))
    request_hash: Mapped[str] = mapped_column(String(64))
    external_id: Mapped[str | None] = mapped_column(String(200))
    generation: Mapped[int] = mapped_column(Integer)

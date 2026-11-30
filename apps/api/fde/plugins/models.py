from sqlalchemy import Integer, String, UniqueConstraint
from sqlalchemy.dialects.postgresql import JSONB
from sqlalchemy.orm import Mapped, mapped_column

from fde.core.db import Base, Entity


class AgentRun(Entity, Base):
    __tablename__ = "runs"
    __table_args__ = {"schema": "plugins"}
    project_id: Mapped[str] = mapped_column(String(36), index=True)
    owner_id: Mapped[str] = mapped_column(String(36))
    plugin: Mapped[str] = mapped_column(String(100))
    plugin_version: Mapped[str] = mapped_column(String(30))
    provider: Mapped[str] = mapped_column(String(100))
    model: Mapped[str] = mapped_column(String(200))
    version_ids: Mapped[list] = mapped_column(JSONB)
    state: Mapped[str] = mapped_column(String(30), default="queued")
    candidates: Mapped[list] = mapped_column(JSONB, default=list)
    result_metadata: Mapped[dict] = mapped_column(JSONB, default=dict)
    job_id: Mapped[str | None] = mapped_column(String(36))


class Confirmation(Entity, Base):
    __tablename__ = "confirmations"
    __table_args__ = (UniqueConstraint("run_id", "candidate_index"), {"schema": "plugins"})
    run_id: Mapped[str] = mapped_column(String(36))
    candidate_index: Mapped[int] = mapped_column(Integer)
    requirement_version_id: Mapped[str] = mapped_column(String(36))
    task_id: Mapped[str] = mapped_column(String(36))
    actor_id: Mapped[str] = mapped_column(String(36))

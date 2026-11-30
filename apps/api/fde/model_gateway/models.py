from datetime import datetime

from sqlalchemy import Boolean, DateTime, Integer, String
from sqlalchemy.dialects.postgresql import JSONB
from sqlalchemy.orm import Mapped, mapped_column

from fde.core.db import Base, Entity


class ProjectAIPolicy(Entity, Base):
    __tablename__ = "policies"
    __table_args__ = {"schema": "model_gateway"}
    project_id: Mapped[str] = mapped_column(String(36), unique=True)
    allowed_providers: Mapped[list] = mapped_column(JSONB, default=list)
    allowed_regions: Mapped[list] = mapped_column(JSONB, default=list)
    allow_customer_data: Mapped[bool] = mapped_column(Boolean, default=False)
    allow_cloud_code: Mapped[bool] = mapped_column(Boolean, default=False)
    allowed_agents: Mapped[list] = mapped_column(JSONB, default=list)
    retention_days: Mapped[int] = mapped_column(Integer, default=30)
    daily_invocation_limit: Mapped[int] = mapped_column(Integer, default=100)


class ModelInvocation(Entity, Base):
    __tablename__ = "invocations"
    __table_args__ = {"schema": "model_gateway"}
    call_key: Mapped[str] = mapped_column(String(64), unique=True)
    project_id: Mapped[str] = mapped_column(String(36), index=True)
    actor_id: Mapped[str] = mapped_column(String(36))
    provider: Mapped[str] = mapped_column(String(100))
    model: Mapped[str] = mapped_column(String(200))
    purpose: Mapped[str] = mapped_column(String(30))
    prompt_version: Mapped[str] = mapped_column(String(100))
    state: Mapped[str] = mapped_column(String(30), default="sent")
    policy_revision: Mapped[int] = mapped_column(Integer)
    request_hash: Mapped[str] = mapped_column(String(64))
    usage: Mapped[dict] = mapped_column(JSONB, default=dict)
    reconciliation: Mapped[dict] = mapped_column(JSONB, default=dict)
    completed_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True))

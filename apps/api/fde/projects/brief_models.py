from datetime import datetime

from sqlalchemy import CheckConstraint, DateTime, Integer, String, Text, UniqueConstraint
from sqlalchemy.dialects.postgresql import JSONB
from sqlalchemy.orm import Mapped, mapped_column

from fde.core.db import Base, Entity


class ProjectLivingBrief(Entity, Base):
    __tablename__ = "living_briefs"
    __table_args__ = (UniqueConstraint("project_id", name="living_brief_project"),
                      {"schema": "projects"})

    project_id: Mapped[str] = mapped_column(String(36))
    content: Mapped[dict] = mapped_column(JSONB)
    updated_by: Mapped[str] = mapped_column(String(36))
    accepted_proposal_id: Mapped[str | None] = mapped_column(String(36))


class ProjectBriefProposal(Entity, Base):
    __tablename__ = "brief_proposals"
    __table_args__ = (
        CheckConstraint("state IN ('pending', 'accepted', 'rejected')", name="brief_proposal_state"),
        CheckConstraint("source IN ('human', 'ai', 'device')", name="brief_proposal_source"),
        {"schema": "projects"},
    )

    project_id: Mapped[str] = mapped_column(String(36), index=True)
    base_revision: Mapped[int] = mapped_column(Integer)
    content: Mapped[dict] = mapped_column(JSONB)
    rationale: Mapped[str] = mapped_column(Text, default="")
    source: Mapped[str] = mapped_column(String(20))
    proposed_by: Mapped[str] = mapped_column(String(36))
    source_device_id: Mapped[str | None] = mapped_column(String(36))
    state: Mapped[str] = mapped_column(String(20), default="pending")
    decided_by: Mapped[str | None] = mapped_column(String(36))
    decided_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True))
    applied_revision: Mapped[int | None] = mapped_column(Integer)

from sqlalchemy import DateTime, String, Text, UniqueConstraint
from sqlalchemy.dialects.postgresql import JSONB
from sqlalchemy.orm import Mapped, mapped_column

from fde.core.db import Base, Entity


class InboxItem(Entity, Base):
    __tablename__ = "items"
    __table_args__ = {"schema": "inbox"}
    owner_id: Mapped[str] = mapped_column(String(36), index=True)
    title: Mapped[str] = mapped_column(String(255))
    source_kind: Mapped[str] = mapped_column(String(40))
    source_reference: Mapped[str | None] = mapped_column(Text)
    source_time: Mapped[object | None] = mapped_column(DateTime(timezone=True))
    completeness: Mapped[str] = mapped_column(String(30))
    asset_version_id: Mapped[str | None] = mapped_column(String(36))
    capture_session_id: Mapped[str | None] = mapped_column(String(36))
    metadata_json: Mapped[dict] = mapped_column(JSONB, default=dict)
    state: Mapped[str] = mapped_column(String(30), default="unassigned")


class ProjectCandidate(Entity, Base):
    __tablename__ = "project_candidates"
    __table_args__ = (
        UniqueConstraint("item_id", "project_id", name="inbox_item_project"),
        {"schema": "inbox"},
    )
    item_id: Mapped[str] = mapped_column(String(36), index=True)
    project_id: Mapped[str] = mapped_column(String(36), index=True)
    classification: Mapped[str] = mapped_column(String(30))
    reason: Mapped[str] = mapped_column(Text, default="")
    confirmed: Mapped[bool] = mapped_column(default=False)
    suggested_by: Mapped[str] = mapped_column(String(20), default="human")

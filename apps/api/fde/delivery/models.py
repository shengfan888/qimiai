from datetime import datetime

from sqlalchemy import DateTime, String, Text, UniqueConstraint
from sqlalchemy.dialects.postgresql import JSONB
from sqlalchemy.orm import Mapped, mapped_column

from fde.core.db import Base, Entity


class ReleaseManifest(Entity, Base):
    __tablename__ = "releases"
    __table_args__ = {"schema": "delivery"}

    project_id: Mapped[str] = mapped_column(String(36), index=True)
    title: Mapped[str] = mapped_column(String(200))
    notes: Mapped[str] = mapped_column(Text, default="")
    state: Mapped[str] = mapped_column(String(32), default="draft")
    manifest: Mapped[dict] = mapped_column(JSONB)
    manifest_sha256: Mapped[str | None] = mapped_column(String(64))
    audience_principal_ids: Mapped[list] = mapped_column(JSONB, default=list)
    frozen_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True))
    published_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True))


class Acceptance(Entity, Base):
    __tablename__ = "acceptances"
    __table_args__ = (UniqueConstraint("release_id"), {"schema": "delivery"})

    project_id: Mapped[str] = mapped_column(String(36), index=True)
    release_id: Mapped[str] = mapped_column(String(36))
    manifest_sha256: Mapped[str] = mapped_column(String(64))
    principal_id: Mapped[str] = mapped_column(String(36))
    decision: Mapped[str] = mapped_column(String(32))
    comment: Mapped[str] = mapped_column(Text, default="")


class PortalProject(Entity, Base):
    __tablename__ = "portal_projects"
    __table_args__ = {"schema": "delivery"}

    name: Mapped[str] = mapped_column(String(200))
    status: Mapped[str] = mapped_column(String(32))
    summary: Mapped[str] = mapped_column(Text)
    milestones: Mapped[list] = mapped_column(JSONB, default=list)
    published_at: Mapped[datetime] = mapped_column(DateTime(timezone=True))


class PortalContact(Entity, Base):
    __tablename__ = "portal_contacts"
    __table_args__ = {"schema": "delivery"}

    project_id: Mapped[str] = mapped_column(String(36), index=True)
    principal_id: Mapped[str] = mapped_column(String(36))
    display_name: Mapped[str] = mapped_column(String(200))
    active: Mapped[bool] = mapped_column(default=True)


class PortalRequirement(Entity, Base):
    __tablename__ = "portal_requirements"
    __table_args__ = {"schema": "delivery"}

    project_id: Mapped[str] = mapped_column(String(36), index=True)
    requirement_id: Mapped[str] = mapped_column(String(36))
    version: Mapped[int]
    title: Mapped[str] = mapped_column(String(200))
    description: Mapped[str] = mapped_column(Text)
    state: Mapped[str] = mapped_column(String(32), default="pending_confirmation")
    published_at: Mapped[datetime] = mapped_column(DateTime(timezone=True))
    confirmed_by: Mapped[str | None] = mapped_column(String(36))
    confirmed_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True))


class PortalSubmission(Entity, Base):
    __tablename__ = "portal_submissions"
    __table_args__ = {"schema": "delivery"}

    project_id: Mapped[str] = mapped_column(String(36), index=True)
    author_id: Mapped[str] = mapped_column(String(36), index=True)
    title: Mapped[str] = mapped_column(String(200))
    body: Mapped[str] = mapped_column(Text)
    asset_version_ids: Mapped[list] = mapped_column(JSONB, default=list)
    clarifications: Mapped[list] = mapped_column(JSONB, default=list)
    duplicate_of: Mapped[str | None] = mapped_column(String(36))
    material_request_id: Mapped[str | None] = mapped_column(String(36))
    state: Mapped[str] = mapped_column(String(32), default="received")


class PortalMaterialRequest(Entity, Base):
    __tablename__ = "portal_material_requests"
    __table_args__ = {"schema": "delivery"}

    project_id: Mapped[str] = mapped_column(String(36), index=True)
    title: Mapped[str] = mapped_column(String(200))
    instructions: Mapped[str] = mapped_column(Text)
    state: Mapped[str] = mapped_column(String(32), default="open")


class PortalRelease(Entity, Base):
    __tablename__ = "portal_releases"
    __table_args__ = {"schema": "delivery"}

    project_id: Mapped[str] = mapped_column(String(36), index=True)
    title: Mapped[str] = mapped_column(String(200))
    notes: Mapped[str] = mapped_column(Text)
    state: Mapped[str] = mapped_column(String(32), default="published")
    manifest: Mapped[dict] = mapped_column(JSONB)
    manifest_sha256: Mapped[str] = mapped_column(String(64))
    audience_principal_ids: Mapped[list] = mapped_column(JSONB, default=list)
    published_at: Mapped[datetime] = mapped_column(DateTime(timezone=True))
    acceptance_snapshot: Mapped[dict | None] = mapped_column(JSONB, nullable=True)

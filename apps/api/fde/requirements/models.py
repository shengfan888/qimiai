from sqlalchemy import String, Text, UniqueConstraint
from sqlalchemy.dialects.postgresql import JSONB
from sqlalchemy.orm import Mapped, mapped_column

from fde.core.db import Base, Entity


class Submission(Entity, Base):
    __tablename__ = "submissions"
    __table_args__ = {"schema": "requirements"}

    project_id: Mapped[str] = mapped_column(String(36), index=True)
    author_id: Mapped[str] = mapped_column(String(36))
    title: Mapped[str] = mapped_column(String(200))
    body: Mapped[str] = mapped_column(Text)
    asset_version_ids: Mapped[list] = mapped_column(JSONB, default=list)
    fingerprint: Mapped[str] = mapped_column(String(64), index=True)
    duplicate_of: Mapped[str | None] = mapped_column(String(36))
    material_request_id: Mapped[str | None] = mapped_column(String(36))
    origin: Mapped[str] = mapped_column(String(32))


class Clarification(Entity, Base):
    __tablename__ = "clarifications"
    __table_args__ = {"schema": "requirements"}

    project_id: Mapped[str] = mapped_column(String(36), index=True)
    submission_id: Mapped[str] = mapped_column(String(36), index=True)
    author_id: Mapped[str] = mapped_column(String(36))
    body: Mapped[str] = mapped_column(Text)
    audience: Mapped[str] = mapped_column(String(32))


class Requirement(Entity, Base):
    __tablename__ = "requirements"
    __table_args__ = {"schema": "requirements"}

    project_id: Mapped[str] = mapped_column(String(36), index=True)
    current_version_id: Mapped[str | None] = mapped_column(String(36))


class RequirementVersion(Entity, Base):
    __tablename__ = "requirement_versions"
    __table_args__ = (UniqueConstraint("requirement_id", "version"), {"schema": "requirements"})

    project_id: Mapped[str] = mapped_column(String(36), index=True)
    requirement_id: Mapped[str] = mapped_column(String(36), index=True)
    version: Mapped[int]
    title: Mapped[str] = mapped_column(String(200))
    description: Mapped[str] = mapped_column(Text)
    state: Mapped[str] = mapped_column(String(32), default="draft")
    submission_id: Mapped[str | None] = mapped_column(String(36))
    evidence: Mapped[list] = mapped_column(JSONB, default=list)
    source_run_id: Mapped[str | None] = mapped_column(String(36))
    created_by: Mapped[str] = mapped_column(String(36))


class Confirmation(Entity, Base):
    __tablename__ = "confirmations"
    __table_args__ = (
        UniqueConstraint("requirement_version_id", "kind"),
        {"schema": "requirements"},
    )

    project_id: Mapped[str] = mapped_column(String(36), index=True)
    requirement_version_id: Mapped[str] = mapped_column(String(36))
    principal_id: Mapped[str] = mapped_column(String(36))
    kind: Mapped[str] = mapped_column(String(32))


class Task(Entity, Base):
    __tablename__ = "tasks"
    __table_args__ = {"schema": "requirements"}

    project_id: Mapped[str] = mapped_column(String(36), index=True)
    requirement_version_id: Mapped[str | None] = mapped_column(String(36))
    title: Mapped[str] = mapped_column(String(200))
    description: Mapped[str] = mapped_column(Text, default="")
    state: Mapped[str] = mapped_column(String(32), default="pending")
    blocked_reason: Mapped[str | None] = mapped_column(Text)
    assignee_id: Mapped[str | None] = mapped_column(String(36))
    asset_version_ids: Mapped[list] = mapped_column(JSONB, default=list)
    commits: Mapped[list] = mapped_column(JSONB, default=list)
    source_run_id: Mapped[str | None] = mapped_column(String(36))


class ScopeChange(Entity, Base):
    __tablename__ = "scope_changes"
    __table_args__ = {"schema": "requirements"}

    project_id: Mapped[str] = mapped_column(String(36), index=True)
    from_version_id: Mapped[str] = mapped_column(String(36))
    to_version_id: Mapped[str] = mapped_column(String(36))
    reason: Mapped[str] = mapped_column(Text)
    evidence: Mapped[list] = mapped_column(JSONB, default=list)
    state: Mapped[str] = mapped_column(String(32), default="proposed")
    decided_by: Mapped[str | None] = mapped_column(String(36))


class MaterialRequest(Entity, Base):
    __tablename__ = "material_requests"
    __table_args__ = {"schema": "requirements"}

    project_id: Mapped[str] = mapped_column(String(36), index=True)
    title: Mapped[str] = mapped_column(String(200))
    instructions: Mapped[str] = mapped_column(Text)
    state: Mapped[str] = mapped_column(String(32), default="open")

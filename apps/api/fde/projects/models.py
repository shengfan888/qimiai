from datetime import datetime

from sqlalchemy import DateTime, String, Text, UniqueConstraint
from sqlalchemy.orm import Mapped, mapped_column

from fde.core.db import Base, Entity


class CustomerOrg(Entity, Base):
    __tablename__ = "customer_orgs"
    __table_args__ = {"schema": "projects"}

    name: Mapped[str] = mapped_column(String(200))


class Project(Entity, Base):
    __tablename__ = "projects"
    __table_args__ = {"schema": "projects"}

    customer_org_id: Mapped[str] = mapped_column(String(36), index=True)
    name: Mapped[str] = mapped_column(String(200))
    description: Mapped[str] = mapped_column(Text, default="")
    owner_id: Mapped[str] = mapped_column(String(36))
    status: Mapped[str] = mapped_column(String(32), default="active")


class Milestone(Entity, Base):
    __tablename__ = "milestones"
    __table_args__ = {"schema": "projects"}

    project_id: Mapped[str] = mapped_column(String(36), index=True)
    title: Mapped[str] = mapped_column(String(200))
    description: Mapped[str] = mapped_column(Text, default="")
    status: Mapped[str] = mapped_column(String(32), default="planned")
    due_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True))


class CustomerContact(Entity, Base):
    __tablename__ = "customer_contacts"
    __table_args__ = (
        UniqueConstraint("project_id", "principal_id"),
        {"schema": "projects"},
    )

    project_id: Mapped[str] = mapped_column(String(36), index=True)
    principal_id: Mapped[str] = mapped_column(String(36))
    active: Mapped[bool] = mapped_column(default=True)

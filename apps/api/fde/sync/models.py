from sqlalchemy import BigInteger, DateTime, Index, String, Text, UniqueConstraint, text
from sqlalchemy.dialects.postgresql import JSONB
from sqlalchemy.orm import Mapped, mapped_column

from fde.core.db import Base, Entity


class ProjectCursor(Entity, Base):
    __tablename__ = "project_cursors"
    __table_args__ = {"schema": "sync"}
    project_id: Mapped[str] = mapped_column(String(36), unique=True)
    position: Mapped[int] = mapped_column(BigInteger, default=0)
    minimum_cursor: Mapped[int] = mapped_column(BigInteger, default=0)


class Change(Entity, Base):
    __tablename__ = "changes"
    __table_args__ = (
        UniqueConstraint("project_id", "position", name="sync_project_position"),
        {"schema": "sync"},
    )
    project_id: Mapped[str] = mapped_column(String(36), index=True)
    position: Mapped[int] = mapped_column(BigInteger)
    asset_id: Mapped[str] = mapped_column(String(36), index=True)
    kind: Mapped[str] = mapped_column(String(30))
    payload: Mapped[dict] = mapped_column(JSONB)


class Tombstone(Entity, Base):
    __tablename__ = "tombstones"
    __table_args__ = {"schema": "sync"}
    project_id: Mapped[str] = mapped_column(String(36), index=True)
    asset_id: Mapped[str] = mapped_column(String(36), unique=True)
    position: Mapped[int] = mapped_column(BigInteger)
    path: Mapped[str] = mapped_column(Text)
    expires_at: Mapped[object] = mapped_column(DateTime(timezone=True))


class SyncRoot(Entity, Base):
    __tablename__ = "roots"
    __table_args__ = (
        Index("one_directory_writer", "device_id", "root_fingerprint", unique=True,
              postgresql_where=text("status = 'active'")),
        {"schema": "sync"},
    )
    project_id: Mapped[str] = mapped_column(String(36), index=True)
    owner_id: Mapped[str] = mapped_column(String(36))
    device_id: Mapped[str] = mapped_column(String(36))
    root_fingerprint: Mapped[str] = mapped_column(String(128))
    writer_id: Mapped[str] = mapped_column(String(128))
    status: Mapped[str] = mapped_column(String(20), default="active")
    baseline_token: Mapped[str | None] = mapped_column(String(80))
    accepted_cursor: Mapped[int] = mapped_column(BigInteger, default=0)
    baseline_ready: Mapped[bool] = mapped_column(default=False)
    exclusions: Mapped[list] = mapped_column(JSONB, default=list)


class Baseline(Entity, Base):
    __tablename__ = "baselines"
    __table_args__ = {"schema": "sync"}
    root_id: Mapped[str] = mapped_column(String(36), index=True)
    position: Mapped[int] = mapped_column(BigInteger)
    token: Mapped[str] = mapped_column(String(80))
    entries: Mapped[list] = mapped_column(JSONB)
    expires_at: Mapped[object] = mapped_column(DateTime(timezone=True))


class SyncOperation(Entity, Base):
    __tablename__ = "operations"
    __table_args__ = (
        UniqueConstraint("root_id", "operation_key", name="sync_operation_key"),
        {"schema": "sync"},
    )
    root_id: Mapped[str] = mapped_column(String(36), index=True)
    operation_key: Mapped[str] = mapped_column(String(100))
    asset_id: Mapped[str | None] = mapped_column(String(36))
    kind: Mapped[str] = mapped_column(String(30))
    state: Mapped[str] = mapped_column(String(30))
    detail: Mapped[dict] = mapped_column(JSONB, default=dict)

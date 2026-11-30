from sqlalchemy import BigInteger, DateTime, Index, Integer, String, Text, UniqueConstraint
from sqlalchemy.dialects.postgresql import JSONB
from sqlalchemy.orm import Mapped, mapped_column

from fde.core.db import Base, Entity


class Asset(Entity, Base):
    __tablename__ = "assets"
    __table_args__ = (
        UniqueConstraint("scope_key", "path_key", name="asset_scope_path"),
        {"schema": "assets"},
    )
    project_id: Mapped[str | None] = mapped_column(String(36), index=True)
    scope_key: Mapped[str] = mapped_column(String(80))
    filename: Mapped[str] = mapped_column(String(255))
    path: Mapped[str] = mapped_column(Text)
    path_key: Mapped[str] = mapped_column(Text)
    audience: Mapped[str] = mapped_column(String(20), default="private")
    owner_id: Mapped[str] = mapped_column(String(36), index=True)
    submitted_by_id: Mapped[str | None] = mapped_column(String(36), index=True)
    participants: Mapped[list] = mapped_column(JSONB, default=list)
    current_version_id: Mapped[str | None] = mapped_column(String(36))
    status: Mapped[str] = mapped_column(String(20), default="active")
    deleted_at: Mapped[object | None] = mapped_column(DateTime(timezone=True))
    expires_at: Mapped[object | None] = mapped_column(DateTime(timezone=True), index=True)
    retain_until: Mapped[object | None] = mapped_column(DateTime(timezone=True))
    retention_reason: Mapped[str | None] = mapped_column(Text)
    deletion_reason: Mapped[str | None] = mapped_column(String(100))
    erasure_state: Mapped[str] = mapped_column(String(30), default="active")


class AssetVersion(Entity, Base):
    __tablename__ = "versions"
    __table_args__ = {"schema": "assets"}
    asset_id: Mapped[str] = mapped_column(String(36), index=True)
    project_id: Mapped[str | None] = mapped_column(String(36), index=True)
    upload_id: Mapped[str | None] = mapped_column(String(36), unique=True)
    sha256: Mapped[str] = mapped_column(String(64))
    size: Mapped[int] = mapped_column(BigInteger)
    storage_key: Mapped[str] = mapped_column(Text)
    filename: Mapped[str] = mapped_column(String(255))
    media_type: Mapped[str] = mapped_column(String(255))
    restored_from_id: Mapped[str | None] = mapped_column(String(36))
    manifest: Mapped[dict] = mapped_column(JSONB, default=dict)
    deleted_at: Mapped[object | None] = mapped_column(DateTime(timezone=True))


class UploadSession(Entity, Base):
    __tablename__ = "uploads"
    __table_args__ = (Index("upload_expiry", "expires_at", "status"), {"schema": "assets"})
    project_id: Mapped[str | None] = mapped_column(String(36), index=True)
    owner_id: Mapped[str] = mapped_column(String(36), index=True)
    asset_id: Mapped[str | None] = mapped_column(String(36))
    audience: Mapped[str] = mapped_column(String(20))
    filename: Mapped[str] = mapped_column(String(255))
    path: Mapped[str] = mapped_column(Text)
    expected_size: Mapped[int] = mapped_column(BigInteger)
    media_type: Mapped[str] = mapped_column(String(255))
    base_version_id: Mapped[str | None] = mapped_column(String(36))
    object_key: Mapped[str] = mapped_column(Text)
    multipart_id: Mapped[str | None] = mapped_column(Text)
    status: Mapped[str] = mapped_column(String(30), default="uploading")
    expected_sha256: Mapped[str | None] = mapped_column(String(64))
    actual_sha256: Mapped[str | None] = mapped_column(String(64))
    actual_size: Mapped[int | None] = mapped_column(BigInteger)
    verified_key: Mapped[str | None] = mapped_column(Text)
    failure_code: Mapped[str | None] = mapped_column(String(80))
    parts: Mapped[list] = mapped_column(JSONB, default=list)
    expires_at: Mapped[object] = mapped_column(DateTime(timezone=True))
    committed_version_id: Mapped[str | None] = mapped_column(String(36))
    verification_attempts: Mapped[int] = mapped_column(Integer, default=0)


class AssetAssociation(Entity, Base):
    __tablename__ = "associations"
    __table_args__ = (
        UniqueConstraint("asset_id", "project_id", name="asset_project_reference"),
        {"schema": "assets"},
    )
    asset_id: Mapped[str] = mapped_column(String(36), index=True)
    project_id: Mapped[str] = mapped_column(String(36), index=True)
    owner_id: Mapped[str] = mapped_column(String(36))


class LifecycleRecord(Entity, Base):
    __tablename__ = "lifecycle_records"
    __table_args__ = {"schema": "assets"}
    asset_id: Mapped[str] = mapped_column(String(36), index=True)
    actor_id: Mapped[str | None] = mapped_column(String(36))
    action: Mapped[str] = mapped_column(String(50))
    details: Mapped[dict] = mapped_column(JSONB, default=dict)

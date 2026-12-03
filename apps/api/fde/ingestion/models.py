from sqlalchemy import Boolean, Integer, String, Text, UniqueConstraint
from sqlalchemy.dialects.postgresql import JSONB
from sqlalchemy.orm import Mapped, mapped_column

from fde.core.db import Base, Entity


class ProcessingResult(Entity, Base):
    __tablename__ = "results"
    __table_args__ = {"schema": "ingestion"}
    version_id: Mapped[str] = mapped_column(String(36), index=True)
    project_id: Mapped[str | None] = mapped_column(String(36), index=True)
    owner_id: Mapped[str] = mapped_column(String(36))
    audience: Mapped[str] = mapped_column(String(20))
    job_id: Mapped[str | None] = mapped_column(String(36), unique=True)
    kind: Mapped[str] = mapped_column(String(30))
    status: Mapped[str] = mapped_column(String(30))
    processor_version: Mapped[str] = mapped_column(String(255))
    provider: Mapped[str | None] = mapped_column(String(100))
    model: Mapped[str | None] = mapped_column(String(255))
    spans: Mapped[list] = mapped_column(JSONB, default=list)
    warnings: Mapped[list] = mapped_column(JSONB, default=list)
    output_json: Mapped[dict] = mapped_column(JSONB, default=dict)
    isolation: Mapped[str | None] = mapped_column(String(80))
    error_code: Mapped[str | None] = mapped_column(Text)
    index_version: Mapped[str | None] = mapped_column(String(100))
    source_result_id: Mapped[str | None] = mapped_column(String(36))
    is_fixture: Mapped[bool] = mapped_column(default=False)
    adoption_key: Mapped[str | None] = mapped_column(String(36), unique=True)


class EvidenceSelection(Entity, Base):
    __tablename__ = "evidence_selections"
    __table_args__ = {"schema": "ingestion"}
    version_id: Mapped[str] = mapped_column(String(36), unique=True)
    adopted_result_id: Mapped[str] = mapped_column(String(36))


class DerivedArtifact(Entity, Base):
    __tablename__ = "derived_artifacts"
    __table_args__ = {"schema": "ingestion"}
    version_id: Mapped[str] = mapped_column(String(36), index=True)
    result_id: Mapped[str] = mapped_column(String(36), index=True)
    kind: Mapped[str] = mapped_column(String(30))
    storage_key: Mapped[str] = mapped_column(Text)
    state: Mapped[str] = mapped_column(String(20), default="active")


class OcrPageCheckpoint(Entity, Base):
    """Durable page-level OCR checkpoint so multi-page retries never redo completed pages."""
    __tablename__ = "ocr_page_checkpoints"
    __table_args__ = (
        UniqueConstraint("version_id", "provider", "model", "page", name="ocr_page_checkpoint_key"),
        {"schema": "ingestion"},
    )
    version_id: Mapped[str] = mapped_column(String(36), index=True)
    provider: Mapped[str] = mapped_column(String(100))
    model: Mapped[str] = mapped_column(String(255))
    page: Mapped[int] = mapped_column(Integer)
    spans: Mapped[list] = mapped_column(JSONB, default=list)
    output_json: Mapped[dict] = mapped_column(JSONB, default=dict)
    is_fixture: Mapped[bool] = mapped_column(Boolean, default=False)

from pgvector.sqlalchemy import Vector
from sqlalchemy import Computed, Index, Integer, String, Text, UniqueConstraint, text
from sqlalchemy.dialects.postgresql import JSONB, TSVECTOR
from sqlalchemy.orm import Mapped, mapped_column

from fde.core.db import Base, Entity


class IndexGeneration(Entity, Base):
    __tablename__ = "index_generations"
    __table_args__ = (
        UniqueConstraint("scope_key", "name", name="search_scope_index_version"),
        Index("search_one_active_generation", "scope_key", unique=True,
              postgresql_where=text("state = 'active'")),
        {"schema": "search"},
    )
    scope_key: Mapped[str] = mapped_column(String(80), index=True)
    project_id: Mapped[str | None] = mapped_column(String(36))
    owner_id: Mapped[str | None] = mapped_column(String(36))
    name: Mapped[str] = mapped_column(String(100))
    state: Mapped[str] = mapped_column(String(20), default="building")
    tokenizer: Mapped[str] = mapped_column(String(100), default="jieba-0.42.1/simple")
    config_json: Mapped[dict] = mapped_column(JSONB, default=dict)
    source_manifest: Mapped[dict] = mapped_column(JSONB, default=dict)


class SearchEntry(Entity, Base):
    __tablename__ = "entries"
    __table_args__ = (
        UniqueConstraint("generation_id", "version_id", "ordinal", name="search_span_version"),
        Index("search_text_gin", "search_vector", postgresql_using="gin"),
        Index("search_title_trigram", "title", postgresql_using="gin", postgresql_ops={"title": "gin_trgm_ops"}),
        {"schema": "search"},
    )
    generation_id: Mapped[str] = mapped_column(String(36), index=True)
    version_id: Mapped[str] = mapped_column(String(36), index=True)
    asset_id: Mapped[str] = mapped_column(String(36))
    project_id: Mapped[str | None] = mapped_column(String(36), index=True)
    audience: Mapped[str] = mapped_column(String(20))
    owner_id: Mapped[str] = mapped_column(String(36))
    participants: Mapped[list] = mapped_column(JSONB, default=list)
    ordinal: Mapped[int] = mapped_column(Integer)
    title: Mapped[str] = mapped_column(Text)
    content: Mapped[str] = mapped_column(Text)
    tokens: Mapped[str] = mapped_column(Text)
    search_vector: Mapped[object] = mapped_column(TSVECTOR, Computed("to_tsvector('simple'::regconfig, tokens)", persisted=True))
    location: Mapped[dict] = mapped_column(JSONB)


class SemanticVector(Entity, Base):
    __tablename__ = "semantic_vectors"
    __table_args__ = (
        Index("ix_search_semantic_vectors_version_ordinal", "generation_id", "version_id", "ordinal"),
        {"schema": "search"},
    )
    version_id: Mapped[str] = mapped_column(String(36), index=True)
    generation_id: Mapped[str | None] = mapped_column(String(36), index=True)
    ordinal: Mapped[int] = mapped_column(Integer, default=0, server_default="0")
    content_sha256: Mapped[str | None] = mapped_column(String(64))
    model: Mapped[str] = mapped_column(String(255))
    provider: Mapped[str] = mapped_column(String(100))
    dimensions: Mapped[int] = mapped_column(Integer)
    index_version: Mapped[str] = mapped_column(String(100))
    # Dimension is model metadata. Unconfigured gateways never manufacture embeddings.
    embedding: Mapped[list] = mapped_column(Vector())

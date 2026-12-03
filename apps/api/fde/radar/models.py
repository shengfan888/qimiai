from datetime import datetime

from sqlalchemy import (
    Boolean,
    CheckConstraint,
    DateTime,
    ForeignKey,
    Integer,
    String,
    Text,
    UniqueConstraint,
)
from sqlalchemy.dialects.postgresql import JSONB
from sqlalchemy.orm import Mapped, mapped_column

from fde.core.db import Base, Entity, utcnow


class FeedSource(Entity, Base):
    """Globally deduplicated RSS/Atom/JSON feed source with health tracking."""
    __tablename__ = "feed_sources"
    __table_args__ = (
        CheckConstraint("health_state IN ('healthy', 'degraded', 'dead')", name="radar_source_health"),
        CheckConstraint("media_kind IN ('article', 'podcast', 'video')", name="radar_source_media"),
        {"schema": "radar"},
    )

    url: Mapped[str] = mapped_column(String(2048), unique=True)
    site_url: Mapped[str | None] = mapped_column(String(2048))
    title: Mapped[str] = mapped_column(String(300))
    description: Mapped[str] = mapped_column(Text, default="")
    category: Mapped[str] = mapped_column(String(60), default="ai", index=True)
    language: Mapped[str] = mapped_column(String(20), default="en")
    media_kind: Mapped[str] = mapped_column(String(20), default="article")
    is_top200: Mapped[bool] = mapped_column(Boolean, default=False)
    catalog_key: Mapped[str | None] = mapped_column(String(120), unique=True)
    etag: Mapped[str | None] = mapped_column(String(255))
    last_modified: Mapped[str | None] = mapped_column(String(255))
    health_state: Mapped[str] = mapped_column(String(20), default="healthy")
    consecutive_failures: Mapped[int] = mapped_column(Integer, default=0)
    last_fetched_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True))
    next_fetch_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True))
    last_error: Mapped[str | None] = mapped_column(String(500))


class FeedSubscription(Entity, Base):
    """Personal or project-scoped subscription to a FeedSource."""
    __tablename__ = "feed_subscriptions"
    __table_args__ = (
        CheckConstraint("scope IN ('personal', 'project')", name="radar_sub_scope"),
        CheckConstraint("(scope = 'project') = (project_id IS NOT NULL)", name="radar_sub_project"),
        {"schema": "radar"},
    )

    owner_id: Mapped[str] = mapped_column(String(36), index=True)
    source_id: Mapped[str] = mapped_column(ForeignKey("radar.feed_sources.id"), index=True)
    scope: Mapped[str] = mapped_column(String(20), default="personal")
    project_id: Mapped[str | None] = mapped_column(String(36), index=True)
    custom_title: Mapped[str | None] = mapped_column(String(300))
    enabled: Mapped[bool] = mapped_column(Boolean, default=True)
    keywords: Mapped[list] = mapped_column(JSONB, default=list)


class FeedEntry(Entity, Base):
    """Rolling external feed item kept separate from official project Materials until clipped."""
    __tablename__ = "feed_entries"
    __table_args__ = (
        UniqueConstraint("source_id", "external_id", name="radar_entry_source_ext"),
        {"schema": "radar"},
    )

    source_id: Mapped[str] = mapped_column(ForeignKey("radar.feed_sources.id"), index=True)
    external_id: Mapped[str] = mapped_column(String(255))
    url: Mapped[str] = mapped_column(String(2048))
    title: Mapped[str] = mapped_column(String(500))
    author: Mapped[str | None] = mapped_column(String(200))
    summary: Mapped[str] = mapped_column(Text, default="")
    content_markdown: Mapped[str] = mapped_column(Text, default="")
    ai_summary: Mapped[str | None] = mapped_column(Text)
    bilingual_markdown: Mapped[str | None] = mapped_column(Text)
    audio_url: Mapped[str | None] = mapped_column(String(2048))
    published_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), default=utcnow, index=True)
    fetched_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), default=utcnow)
    noise_filtered: Mapped[bool] = mapped_column(Boolean, default=False)


class FeedEntryState(Base):
    """Per-owner private read, star, project-match and clip link state for a FeedEntry."""
    __tablename__ = "feed_entry_states"
    __table_args__ = {"schema": "radar"}

    owner_id: Mapped[str] = mapped_column(String(36), primary_key=True)
    entry_id: Mapped[str] = mapped_column(ForeignKey("radar.feed_entries.id"), primary_key=True)
    read: Mapped[bool] = mapped_column(Boolean, default=False)
    starred: Mapped[bool] = mapped_column(Boolean, default=False)
    clipped_material_id: Mapped[str | None] = mapped_column(String(60))
    matched_project_id: Mapped[str | None] = mapped_column(String(36), index=True)
    updated_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), default=utcnow, onupdate=utcnow)


class RadarCluster(Entity, Base):
    """AI Radar de-noised topic pulse brief aggregating related entries."""
    __tablename__ = "radar_clusters"
    __table_args__ = {"schema": "radar"}

    owner_id: Mapped[str] = mapped_column(String(36), index=True)
    project_id: Mapped[str | None] = mapped_column(String(36), index=True)
    title: Mapped[str] = mapped_column(String(300))
    why_it_matters: Mapped[str] = mapped_column(Text, default="")
    key_facts: Mapped[list] = mapped_column(JSONB, default=list)
    entry_ids: Mapped[list] = mapped_column(JSONB, default=list)
    category: Mapped[str] = mapped_column(String(60), default="ai")
    window_hours: Mapped[int] = mapped_column(Integer, default=24)
    dismissed: Mapped[bool] = mapped_column(Boolean, default=False)

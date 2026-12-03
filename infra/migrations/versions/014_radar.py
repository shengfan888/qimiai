"""Add radar schema for tidings-rss curated feeds, subscriptions, entries, and AI Radar clusters."""
import sqlalchemy as sa
from alembic import op
from sqlalchemy.dialects.postgresql import JSONB

revision = "014_radar"
down_revision = "013_native_login"
branch_labels = None
depends_on = None


def upgrade():
    op.execute("CREATE SCHEMA IF NOT EXISTS radar")
    op.create_table(
        "feed_sources",
        sa.Column("id", sa.String(36), primary_key=True),
        sa.Column("revision", sa.Integer(), nullable=False),
        sa.Column("created_at", sa.DateTime(timezone=True), nullable=False),
        sa.Column("updated_at", sa.DateTime(timezone=True), nullable=False),
        sa.Column("url", sa.String(2048), nullable=False, unique=True),
        sa.Column("site_url", sa.String(2048), nullable=True),
        sa.Column("title", sa.String(300), nullable=False),
        sa.Column("description", sa.Text(), nullable=False, server_default=""),
        sa.Column("category", sa.String(60), nullable=False, server_default="ai"),
        sa.Column("language", sa.String(20), nullable=False, server_default="en"),
        sa.Column("media_kind", sa.String(20), nullable=False, server_default="article"),
        sa.Column("is_top200", sa.Boolean(), nullable=False, server_default=sa.false()),
        sa.Column("catalog_key", sa.String(120), nullable=True, unique=True),
        sa.Column("etag", sa.String(255), nullable=True),
        sa.Column("last_modified", sa.String(255), nullable=True),
        sa.Column("health_state", sa.String(20), nullable=False, server_default="healthy"),
        sa.Column("consecutive_failures", sa.Integer(), nullable=False, server_default="0"),
        sa.Column("last_fetched_at", sa.DateTime(timezone=True), nullable=True),
        sa.Column("next_fetch_at", sa.DateTime(timezone=True), nullable=True),
        sa.Column("last_error", sa.String(500), nullable=True),
        sa.CheckConstraint("health_state IN ('healthy', 'degraded', 'dead')", name="radar_source_health"),
        sa.CheckConstraint("media_kind IN ('article', 'podcast', 'video')", name="radar_source_media"),
        schema="radar",
    )
    op.create_index("ix_radar_feed_sources_category", "feed_sources", ["category"], schema="radar")

    op.create_table(
        "feed_subscriptions",
        sa.Column("id", sa.String(36), primary_key=True),
        sa.Column("revision", sa.Integer(), nullable=False),
        sa.Column("created_at", sa.DateTime(timezone=True), nullable=False),
        sa.Column("updated_at", sa.DateTime(timezone=True), nullable=False),
        sa.Column("owner_id", sa.String(36), nullable=False),
        sa.Column("source_id", sa.String(36), sa.ForeignKey("radar.feed_sources.id"), nullable=False),
        sa.Column("scope", sa.String(20), nullable=False, server_default="personal"),
        sa.Column("project_id", sa.String(36), nullable=True),
        sa.Column("custom_title", sa.String(300), nullable=True),
        sa.Column("enabled", sa.Boolean(), nullable=False, server_default=sa.true()),
        sa.Column("keywords", JSONB(), nullable=False, server_default="[]"),
        sa.CheckConstraint("scope IN ('personal', 'project')", name="radar_sub_scope"),
        sa.CheckConstraint("(scope = 'project') = (project_id IS NOT NULL)", name="radar_sub_project"),
        schema="radar",
    )
    op.create_index("ix_radar_feed_subscriptions_owner_id", "feed_subscriptions", ["owner_id"], schema="radar")
    op.create_index("ix_radar_feed_subscriptions_source_id", "feed_subscriptions", ["source_id"], schema="radar")
    op.create_index("ix_radar_feed_subscriptions_project_id", "feed_subscriptions", ["project_id"], schema="radar")

    op.create_table(
        "feed_entries",
        sa.Column("id", sa.String(36), primary_key=True),
        sa.Column("revision", sa.Integer(), nullable=False),
        sa.Column("created_at", sa.DateTime(timezone=True), nullable=False),
        sa.Column("updated_at", sa.DateTime(timezone=True), nullable=False),
        sa.Column("source_id", sa.String(36), sa.ForeignKey("radar.feed_sources.id"), nullable=False),
        sa.Column("external_id", sa.String(255), nullable=False),
        sa.Column("url", sa.String(2048), nullable=False),
        sa.Column("title", sa.String(500), nullable=False),
        sa.Column("author", sa.String(200), nullable=True),
        sa.Column("summary", sa.Text(), nullable=False, server_default=""),
        sa.Column("content_markdown", sa.Text(), nullable=False, server_default=""),
        sa.Column("ai_summary", sa.Text(), nullable=True),
        sa.Column("bilingual_markdown", sa.Text(), nullable=True),
        sa.Column("audio_url", sa.String(2048), nullable=True),
        sa.Column("published_at", sa.DateTime(timezone=True), nullable=False),
        sa.Column("fetched_at", sa.DateTime(timezone=True), nullable=False),
        sa.Column("noise_filtered", sa.Boolean(), nullable=False, server_default=sa.false()),
        sa.UniqueConstraint("source_id", "external_id", name="radar_entry_source_ext"),
        schema="radar",
    )
    op.create_index("ix_radar_feed_entries_source_id", "feed_entries", ["source_id"], schema="radar")
    op.create_index("ix_radar_feed_entries_published_at", "feed_entries", ["published_at"], schema="radar")

    op.create_table(
        "feed_entry_states",
        sa.Column("owner_id", sa.String(36), primary_key=True),
        sa.Column("entry_id", sa.String(36), sa.ForeignKey("radar.feed_entries.id"), primary_key=True),
        sa.Column("read", sa.Boolean(), nullable=False, server_default=sa.false()),
        sa.Column("starred", sa.Boolean(), nullable=False, server_default=sa.false()),
        sa.Column("clipped_material_id", sa.String(60), nullable=True),
        sa.Column("matched_project_id", sa.String(36), nullable=True),
        sa.Column("updated_at", sa.DateTime(timezone=True), nullable=False),
        schema="radar",
    )
    op.create_index("ix_radar_feed_entry_states_matched_project_id", "feed_entry_states", ["matched_project_id"], schema="radar")

    op.create_table(
        "radar_clusters",
        sa.Column("id", sa.String(36), primary_key=True),
        sa.Column("revision", sa.Integer(), nullable=False),
        sa.Column("created_at", sa.DateTime(timezone=True), nullable=False),
        sa.Column("updated_at", sa.DateTime(timezone=True), nullable=False),
        sa.Column("owner_id", sa.String(36), nullable=False),
        sa.Column("project_id", sa.String(36), nullable=True),
        sa.Column("title", sa.String(300), nullable=False),
        sa.Column("why_it_matters", sa.Text(), nullable=False, server_default=""),
        sa.Column("key_facts", JSONB(), nullable=False, server_default="[]"),
        sa.Column("entry_ids", JSONB(), nullable=False, server_default="[]"),
        sa.Column("category", sa.String(60), nullable=False, server_default="ai"),
        sa.Column("window_hours", sa.Integer(), nullable=False, server_default="24"),
        sa.Column("dismissed", sa.Boolean(), nullable=False, server_default=sa.false()),
        schema="radar",
    )
    op.create_index("ix_radar_radar_clusters_owner_id", "radar_clusters", ["owner_id"], schema="radar")
    op.create_index("ix_radar_radar_clusters_project_id", "radar_clusters", ["project_id"], schema="radar")


def downgrade():
    raise RuntimeError("Use a forward repair migration; destructive downgrades are disabled")

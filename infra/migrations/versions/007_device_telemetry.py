"""Persist the latest bounded report from each authenticated device."""
import sqlalchemy as sa
from alembic import op
from sqlalchemy.dialects import postgresql

revision = "007_device_telemetry"
down_revision = "006_release_acceptance_snapshot"
branch_labels = None
depends_on = None


def upgrade():
    op.create_table("device_telemetry",
        sa.Column("id", sa.String(36), primary_key=True),
        sa.Column("revision", sa.Integer(), nullable=False),
        sa.Column("created_at", sa.DateTime(timezone=True), nullable=False),
        sa.Column("updated_at", sa.DateTime(timezone=True), nullable=False),
        sa.Column("device_id", sa.String(36), nullable=False),
        sa.Column("received_at", sa.DateTime(timezone=True), nullable=False),
        sa.Column("agent_running", sa.Boolean(), nullable=False),
        sa.Column("pending_operations", sa.BigInteger(), nullable=False),
        sa.Column("oldest_pending_at", sa.DateTime(timezone=True)),
        sa.Column("disk_available_bytes", sa.BigInteger()),
        sa.Column("recording_state", sa.String(20), nullable=False),
        sa.Column("recording_tracks", postgresql.JSONB(), nullable=False),
        sa.Column("pending_recording_duration_ms", sa.BigInteger()),
        sa.UniqueConstraint("device_id"), schema="identity")


def downgrade():
    raise RuntimeError("Use a forward repair migration; destructive downgrades are disabled")

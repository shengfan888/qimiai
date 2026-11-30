"""Private source-device-owned copies of structured Agent conversations."""
import sqlalchemy as sa
from alembic import op
from sqlalchemy.dialects import postgresql

revision = "010_agent_sessions"
down_revision = "009_admin_reauthentication"
branch_labels = None
depends_on = None


def upgrade():
    op.create_table("agent_sessions",
        sa.Column("id", sa.String(36), primary_key=True),
        sa.Column("revision", sa.Integer(), nullable=False),
        sa.Column("created_at", sa.DateTime(timezone=True), nullable=False),
        sa.Column("updated_at", sa.DateTime(timezone=True), nullable=False),
        sa.Column("owner_id", sa.String(36), nullable=False),
        sa.Column("device_id", sa.String(36), nullable=False),
        sa.Column("project_id", sa.String(36), nullable=True),
        sa.Column("title", sa.String(300), nullable=False),
        sa.Column("agent", sa.String(30), nullable=False),
        sa.Column("workspace_label", sa.String(200), nullable=False),
        sa.Column("state", sa.String(40), nullable=False),
        sa.Column("archived", sa.Boolean(), nullable=False),
        sa.Column("role_name", sa.String(200), nullable=True),
        sa.Column("model", sa.String(200), nullable=True),
        sa.Column("effort", sa.String(100), nullable=True),
        sa.Column("local_updated_at", sa.DateTime(timezone=True), nullable=False),
        sa.Column("sync_sequence", sa.BigInteger(), nullable=False),
        sa.Column("snapshot_hash", sa.String(64), nullable=False),
        sa.Column("message_count", sa.Integer(), nullable=False),
        sa.Column("messages", postgresql.JSONB(), nullable=False),
        schema="execution")
    op.create_index("ix_execution_agent_sessions_owner_id", "agent_sessions", ["owner_id"], schema="execution")
    op.create_index("ix_execution_agent_sessions_project_id", "agent_sessions", ["project_id"], schema="execution")


def downgrade():
    raise RuntimeError("Use a forward repair migration; destructive downgrades are disabled")

"""Incremental private Agent messages and source-bound artifact handoff cards."""
import sqlalchemy as sa
from alembic import op
from sqlalchemy.dialects import postgresql

revision = "012_agent_turns_artifacts"
down_revision = "011_personas_briefs"
branch_labels = None
depends_on = None


def upgrade():
    op.add_column("agent_sessions", sa.Column("incremental", sa.Boolean(),
                  nullable=False, server_default=sa.false()), schema="execution")
    op.create_table("agent_turns",
        sa.Column("session_id", sa.String(36),
                  sa.ForeignKey("execution.agent_sessions.id"), primary_key=True),
        sa.Column("message_id", sa.String(200), primary_key=True),
        sa.Column("sequence", sa.BigInteger(), nullable=False),
        sa.Column("role", sa.String(20), nullable=False),
        sa.Column("text", sa.Text(), nullable=False),
        sa.Column("final", sa.Boolean(), nullable=False),
        sa.Column("message_created_at", sa.DateTime(timezone=True), nullable=True),
        sa.Column("last_sync_sequence", sa.BigInteger(), nullable=False),
        sa.UniqueConstraint("session_id", "sequence", name="agent_turn_sequence"),
        schema="execution")
    op.create_table("agent_turn_receipts",
        sa.Column("session_id", sa.String(36),
                  sa.ForeignKey("execution.agent_sessions.id"), primary_key=True),
        sa.Column("sync_sequence", sa.BigInteger(), primary_key=True),
        sa.Column("request_hash", sa.String(64), nullable=False),
        sa.Column("result", postgresql.JSONB(), nullable=False),
        schema="execution")
    op.create_table("artifacts",
        sa.Column("id", sa.String(36), primary_key=True),
        sa.Column("revision", sa.Integer(), nullable=False),
        sa.Column("created_at", sa.DateTime(timezone=True), nullable=False),
        sa.Column("updated_at", sa.DateTime(timezone=True), nullable=False),
        sa.Column("owner_id", sa.String(36), nullable=False),
        sa.Column("project_id", sa.String(36), nullable=True),
        sa.Column("session_id", sa.String(36),
                  sa.ForeignKey("execution.agent_sessions.id"), nullable=False),
        sa.Column("message_id", sa.String(200), nullable=False),
        sa.Column("title", sa.String(300), nullable=False),
        sa.Column("kind", sa.String(30), nullable=False),
        sa.Column("audience", sa.String(20), nullable=False),
        sa.Column("asset_version_id", sa.String(36), nullable=True),
        sa.Column("preview_url", sa.String(2048), nullable=True),
        sa.Column("content", sa.Text(), nullable=True),
        schema="execution")
    for field in ("owner_id", "project_id", "session_id"):
        op.create_index(f"ix_execution_artifacts_{field}", "artifacts", [field], schema="execution")


def downgrade():
    raise RuntimeError("Use a forward repair migration; destructive downgrades are disabled")

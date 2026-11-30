"""Versioned persona registry and human-confirmed project living briefs."""
import sqlalchemy as sa
from alembic import op
from sqlalchemy.dialects import postgresql

revision = "011_personas_briefs"
down_revision = "010_agent_sessions"
branch_labels = None
depends_on = None


def entity_columns():
    return [sa.Column("id", sa.String(36), primary_key=True),
            sa.Column("revision", sa.Integer(), nullable=False),
            sa.Column("created_at", sa.DateTime(timezone=True), nullable=False),
            sa.Column("updated_at", sa.DateTime(timezone=True), nullable=False)]


def upgrade():
    op.execute("CREATE SCHEMA IF NOT EXISTS personas")
    op.create_table("personas", *entity_columns(),
        sa.Column("owner_id", sa.String(36), nullable=False),
        sa.Column("project_id", sa.String(36), nullable=True),
        sa.Column("scope", sa.String(20), nullable=False),
        sa.Column("name", sa.String(100), nullable=False),
        sa.Column("description", sa.String(500), nullable=False),
        sa.Column("core_charter", sa.Text(), nullable=False),
        sa.Column("workflow_rules", postgresql.JSONB(), nullable=False),
        sa.Column("playbook_markdown", sa.Text(), nullable=False),
        sa.Column("recommended_thinking_effort", sa.String(30), nullable=True),
        sa.Column("archived", sa.Boolean(), nullable=False),
        sa.CheckConstraint("scope IN ('private', 'project', 'team')", name="persona_scope"),
        sa.CheckConstraint("(scope = 'project') = (project_id IS NOT NULL)",
                           name="persona_project_scope"), schema="personas")
    op.create_index("ix_personas_personas_owner_id", "personas", ["owner_id"], schema="personas")
    op.create_index("ix_personas_personas_project_id", "personas", ["project_id"], schema="personas")
    op.create_table("living_briefs", *entity_columns(),
        sa.Column("project_id", sa.String(36), nullable=False),
        sa.Column("content", postgresql.JSONB(), nullable=False),
        sa.Column("updated_by", sa.String(36), nullable=False),
        sa.Column("accepted_proposal_id", sa.String(36), nullable=True),
        sa.UniqueConstraint("project_id", name="living_brief_project"), schema="projects")
    op.create_table("brief_proposals", *entity_columns(),
        sa.Column("project_id", sa.String(36), nullable=False),
        sa.Column("base_revision", sa.Integer(), nullable=False),
        sa.Column("content", postgresql.JSONB(), nullable=False),
        sa.Column("rationale", sa.Text(), nullable=False),
        sa.Column("source", sa.String(20), nullable=False),
        sa.Column("proposed_by", sa.String(36), nullable=False),
        sa.Column("source_device_id", sa.String(36), nullable=True),
        sa.Column("state", sa.String(20), nullable=False),
        sa.Column("decided_by", sa.String(36), nullable=True),
        sa.Column("decided_at", sa.DateTime(timezone=True), nullable=True),
        sa.Column("applied_revision", sa.Integer(), nullable=True),
        sa.CheckConstraint("state IN ('pending', 'accepted', 'rejected')",
                           name="brief_proposal_state"),
        sa.CheckConstraint("source IN ('human', 'ai', 'device')", name="brief_proposal_source"),
        schema="projects")
    op.create_index("ix_projects_brief_proposals_project_id", "brief_proposals", ["project_id"],
                    schema="projects")


def downgrade():
    raise RuntimeError("Use a forward repair migration; destructive downgrades are disabled")

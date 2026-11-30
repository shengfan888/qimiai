"""Persist request policy fences, execution generations and explicit submission provenance."""
import sqlalchemy as sa
from alembic import op
from sqlalchemy.dialects.postgresql import JSONB

revision = "002_boundary_fencing"
down_revision = "001_initial"
branch_labels = None
depends_on = None


def upgrade():
    op.add_column("idempotency", sa.Column("policy_revisions", JSONB(), nullable=False,
                  server_default=sa.text("'{}'::jsonb")), schema="identity")
    op.add_column("runs", sa.Column("generation", sa.Integer(), nullable=False,
                  server_default="0"), schema="execution")
    op.add_column("assets", sa.Column("submitted_by_id", sa.String(36), nullable=True), schema="assets")
    op.alter_column("idempotency", "policy_revisions", server_default=None, schema="identity")
    op.alter_column("runs", "generation", server_default=None, schema="execution")


def downgrade():
    raise RuntimeError("Use a forward repair migration")

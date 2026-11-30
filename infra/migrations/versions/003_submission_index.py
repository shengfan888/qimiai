"""Index explicit submitted-file provenance."""
from alembic import op

revision = "003_submission_index"
down_revision = "002_boundary_fencing"
branch_labels = None
depends_on = None


def upgrade():
    op.create_index("ix_assets_assets_submitted_by_id", "assets", ["submitted_by_id"], schema="assets")


def downgrade():
    raise RuntimeError("Use a forward repair migration")

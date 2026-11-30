"""Add optional device-reported persistent sync conflict counts."""
import sqlalchemy as sa
from alembic import op

revision = "008_device_sync_conflicts"
down_revision = "007_device_telemetry"
branch_labels = None
depends_on = None


def upgrade():
    op.add_column("device_telemetry", sa.Column("sync_conflict_count", sa.BigInteger(), nullable=True),
                  schema="identity")


def downgrade():
    raise RuntimeError("Use a forward repair migration; destructive downgrades are disabled")

"""Bind short-lived administrator reauthentication to an internal session."""
import sqlalchemy as sa
from alembic import op

revision = "009_admin_reauthentication"
down_revision = "008_device_sync_conflicts"
branch_labels = None
depends_on = None


def upgrade():
    op.add_column("sessions", sa.Column("admin_unlocked_until", sa.DateTime(timezone=True),
                                       nullable=True), schema="identity")
    op.add_column("sessions", sa.Column("admin_reauth_state_hash", sa.String(64), nullable=True),
                  schema="identity")
    op.add_column("login_states", sa.Column("purpose", sa.String(20), nullable=False,
                                           server_default="login"), schema="identity")
    op.add_column("login_states", sa.Column("reauth_session_id", sa.String(36), nullable=True),
                  schema="identity")
    op.add_column("login_states", sa.Column("reauth_principal_id", sa.String(36), nullable=True),
                  schema="identity")


def downgrade():
    raise RuntimeError("Use a forward repair migration; destructive downgrades are disabled")

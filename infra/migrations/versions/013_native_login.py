"""Short-lived PKCE grants for ordinary native application login."""
import sqlalchemy as sa
from alembic import op

revision = "013_native_login"
down_revision = "012_agent_turns_artifacts"
branch_labels = None
depends_on = None


def upgrade():
    for name, size in (("native_state", 128), ("native_challenge", 43),
                       ("native_device_name", 100)):
        op.add_column("login_states", sa.Column(name, sa.String(size), nullable=True),
                      schema="identity")
    op.create_table("native_login_grants",
        sa.Column("id", sa.String(36), primary_key=True),
        sa.Column("revision", sa.Integer(), nullable=False),
        sa.Column("created_at", sa.DateTime(timezone=True), nullable=False),
        sa.Column("updated_at", sa.DateTime(timezone=True), nullable=False),
        sa.Column("principal_id", sa.String(36), nullable=False),
        sa.Column("code_hash", sa.String(64), nullable=False, unique=True),
        sa.Column("challenge", sa.String(43), nullable=False),
        sa.Column("device_name", sa.String(100), nullable=False),
        sa.Column("expires_at", sa.DateTime(timezone=True), nullable=False),
        sa.Column("consumed", sa.Boolean(), nullable=False), schema="identity")
    op.create_index("ix_identity_native_login_grants_principal_id", "native_login_grants",
                    ["principal_id"], schema="identity")


def downgrade():
    raise RuntimeError("Use a forward repair migration; destructive downgrades are disabled")

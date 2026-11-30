"""Expose immutable acceptance details through the independent portal projection."""
import sqlalchemy as sa
from alembic import op
from sqlalchemy.dialects import postgresql

revision = "006_release_acceptance_snapshot"
down_revision = "005_email_digest"
branch_labels = None
depends_on = None


def upgrade():
    op.add_column("portal_releases", sa.Column(
        "acceptance_snapshot", postgresql.JSONB(), nullable=True,
    ), schema="delivery")
    # Copy only the acceptance of this exact published manifest. No identity joins,
    # internal notes, or unrelated acceptances enter the portal projection.
    op.execute(sa.text("""
        UPDATE delivery.portal_releases AS published
        SET acceptance_snapshot = jsonb_build_object(
            'id', accepted.id,
            'revision', accepted.revision,
            'release_id', accepted.release_id,
            'manifest_sha256', accepted.manifest_sha256,
            'principal_id', accepted.principal_id,
            'decision', accepted.decision,
            'comment', accepted.comment,
            'created_at', accepted.created_at
        )
        FROM delivery.acceptances AS accepted
        WHERE accepted.release_id = published.id
          AND accepted.project_id = published.project_id
          AND accepted.manifest_sha256 = published.manifest_sha256
          AND ((accepted.decision = 'accept' AND published.state = 'accepted')
            OR (accepted.decision = 'reject' AND published.state = 'rejected'))
          AND published.acceptance_snapshot IS NULL
    """))


def downgrade():
    raise RuntimeError("Use a forward repair migration; destructive downgrades are disabled")

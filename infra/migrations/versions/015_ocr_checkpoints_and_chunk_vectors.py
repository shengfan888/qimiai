"""Add page-level OCR checkpoints and chunk-level ordinal on semantic vectors."""
import sqlalchemy as sa
from alembic import op
from sqlalchemy.dialects.postgresql import JSONB

revision = "015_ocr_and_chunk_vectors"
down_revision = "014_radar"
branch_labels = None
depends_on = None


def upgrade():
    op.create_table(
        "ocr_page_checkpoints",
        sa.Column("id", sa.String(36), primary_key=True),
        sa.Column("revision", sa.Integer(), nullable=False),
        sa.Column("created_at", sa.DateTime(timezone=True), nullable=False),
        sa.Column("updated_at", sa.DateTime(timezone=True), nullable=False),
        sa.Column("version_id", sa.String(36), nullable=False),
        sa.Column("provider", sa.String(100), nullable=False),
        sa.Column("model", sa.String(255), nullable=False),
        sa.Column("page", sa.Integer(), nullable=False),
        sa.Column("spans", JSONB(), nullable=False, server_default="[]"),
        sa.Column("output_json", JSONB(), nullable=False, server_default="{}"),
        sa.Column("is_fixture", sa.Boolean(), nullable=False, server_default=sa.false()),
        sa.UniqueConstraint("version_id", "provider", "model", "page", name="ocr_page_checkpoint_key"),
        schema="ingestion",
    )
    op.create_index("ix_ingestion_ocr_page_checkpoints_version_id", "ocr_page_checkpoints",
                    ["version_id"], schema="ingestion")
    op.add_column(
        "semantic_vectors",
        sa.Column("ordinal", sa.Integer(), nullable=False, server_default="0"),
        schema="search",
    )
    op.create_index(
        "ix_search_semantic_vectors_version_ordinal",
        "semantic_vectors",
        ["generation_id", "version_id", "ordinal"],
        schema="search",
    )


def downgrade():
    raise RuntimeError("Use a forward repair migration; destructive downgrades are disabled")

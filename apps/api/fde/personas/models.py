from sqlalchemy import Boolean, CheckConstraint, String, Text
from sqlalchemy.dialects.postgresql import JSONB
from sqlalchemy.orm import Mapped, mapped_column

from fde.core.db import Base, Entity


class Persona(Entity, Base):
    __tablename__ = "personas"
    __table_args__ = (
        CheckConstraint("scope IN ('private', 'project', 'team')", name="persona_scope"),
        CheckConstraint("(scope = 'project') = (project_id IS NOT NULL)",
                        name="persona_project_scope"),
        {"schema": "personas"},
    )

    owner_id: Mapped[str] = mapped_column(String(36), index=True)
    project_id: Mapped[str | None] = mapped_column(String(36), index=True)
    scope: Mapped[str] = mapped_column(String(20))
    name: Mapped[str] = mapped_column(String(100))
    description: Mapped[str] = mapped_column(String(500), default="")
    core_charter: Mapped[str] = mapped_column(Text)
    workflow_rules: Mapped[list] = mapped_column(JSONB, default=list)
    playbook_markdown: Mapped[str] = mapped_column(Text, default="")
    recommended_thinking_effort: Mapped[str | None] = mapped_column(String(30))
    archived: Mapped[bool] = mapped_column(Boolean, default=False)

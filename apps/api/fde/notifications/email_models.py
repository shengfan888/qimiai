from datetime import date, datetime

from sqlalchemy import Date, DateTime, String, UniqueConstraint
from sqlalchemy.orm import Mapped, mapped_column

from fde.core.db import Base, Entity


class EmailPreference(Entity, Base):
    __tablename__ = "email_preferences"
    __table_args__ = (UniqueConstraint("principal_id"), {"schema": "notifications"})

    principal_id: Mapped[str] = mapped_column(String(36))
    enabled: Mapped[bool] = mapped_column(default=False)
    consented_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True))


class EmailDelivery(Entity, Base):
    """Independent side-effect ledger; never contains a recipient address or business text."""

    __tablename__ = "email_deliveries"
    __table_args__ = (
        UniqueConstraint("recipient_id", "window_date", name="email_delivery_recipient_day"),
        {"schema": "notifications"},
    )

    recipient_id: Mapped[str] = mapped_column(String(36), index=True)
    window_date: Mapped[date] = mapped_column(Date)
    state: Mapped[str] = mapped_column(String(20), default="unknown")
    generation: Mapped[int]
    preference_revision: Mapped[int]
    recipient_hash: Mapped[str] = mapped_column(String(64))
    unread_count: Mapped[int]
    open_todo_count: Mapped[int]
    message_id: Mapped[str] = mapped_column(String(255))
    error_code: Mapped[str | None] = mapped_column(String(80))
    completed_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True))

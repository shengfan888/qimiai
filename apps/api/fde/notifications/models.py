from datetime import datetime

from sqlalchemy import BigInteger, DateTime, Identity, Index, Integer, String, UniqueConstraint
from sqlalchemy.dialects.postgresql import JSONB
from sqlalchemy.orm import Mapped, mapped_column

from fde.core.db import Base, Entity, new_id, utcnow
from fde.notifications.email_models import EmailDelivery as EmailDelivery
from fde.notifications.email_models import EmailPreference as EmailPreference


class Outbox(Base):
    __tablename__ = "outbox"
    __table_args__ = {"schema": "notifications"}
    id: Mapped[str] = mapped_column(String(36), primary_key=True, default=new_id)
    source_order: Mapped[int] = mapped_column(BigInteger, Identity(), unique=True)
    envelope: Mapped[dict] = mapped_column(JSONB)
    created_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), default=utcnow)


class EventLog(Base):
    __tablename__ = "events"
    __table_args__ = {"schema": "notifications"}
    position: Mapped[int] = mapped_column(BigInteger, primary_key=True)
    event_id: Mapped[str] = mapped_column(String(36), unique=True)
    project_id: Mapped[str | None] = mapped_column(String(36), index=True)
    envelope: Mapped[dict] = mapped_column(JSONB)
    created_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), default=utcnow)


class EventState(Base):
    __tablename__ = "event_state"
    __table_args__ = {"schema": "notifications"}
    id: Mapped[int] = mapped_column(Integer, primary_key=True, default=1)
    last_position: Mapped[int] = mapped_column(BigInteger, default=0)
    floor_position: Mapped[int] = mapped_column(BigInteger, default=0)


class Notification(Entity, Base):
    """Recipient projection, deliberately independent of event-log retention."""

    __tablename__ = "notifications"
    __table_args__ = (
        UniqueConstraint("event_id", "recipient_id", name="notification_event_recipient"),
        Index("notification_recipient_cursor", "recipient_id", "surface", "id"),
        {"schema": "notifications"},
    )

    event_id: Mapped[str] = mapped_column(String(36))
    event_position: Mapped[int] = mapped_column(BigInteger)
    recipient_id: Mapped[str] = mapped_column(String(36))
    project_id: Mapped[str] = mapped_column(String(36), index=True)
    surface: Mapped[str] = mapped_column(String(16))
    code: Mapped[str] = mapped_column(String(64))
    target_type: Mapped[str] = mapped_column(String(32))
    target_id: Mapped[str] = mapped_column(String(36))
    # Keep only routing metadata. Never persist an event payload, title or excerpt here.
    participants: Mapped[list] = mapped_column(JSONB, default=list)
    occurred_at: Mapped[datetime] = mapped_column(DateTime(timezone=True))
    requires_action: Mapped[bool] = mapped_column(default=False)
    read_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True))
    resolved_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True))

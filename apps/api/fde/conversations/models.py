from datetime import datetime

from sqlalchemy import DateTime, String, Text, UniqueConstraint
from sqlalchemy.dialects.postgresql import JSONB
from sqlalchemy.orm import Mapped, mapped_column

from fde.core.db import Base, Entity


class Conversation(Entity, Base):
    __tablename__ = "conversations"
    __table_args__ = {"schema": "conversations"}

    project_id: Mapped[str] = mapped_column(String(36), index=True)
    kind: Mapped[str] = mapped_column(String(32))
    title: Mapped[str] = mapped_column(String(200))
    created_by: Mapped[str] = mapped_column(String(36))
    history_mode: Mapped[str] = mapped_column(String(32), default="since_join")


class Member(Entity, Base):
    __tablename__ = "members"
    __table_args__ = (
        UniqueConstraint("conversation_id", "principal_id"),
        {"schema": "conversations"},
    )

    project_id: Mapped[str] = mapped_column(String(36), index=True)
    conversation_id: Mapped[str] = mapped_column(String(36), index=True)
    principal_id: Mapped[str] = mapped_column(String(36), index=True)
    active: Mapped[bool] = mapped_column(default=True)
    history_since: Mapped[datetime] = mapped_column(DateTime(timezone=True))
    joined_at: Mapped[datetime] = mapped_column(DateTime(timezone=True))
    last_read_id: Mapped[str | None] = mapped_column(String(36))


class Message(Entity, Base):
    __tablename__ = "messages"
    __table_args__ = (
        UniqueConstraint("conversation_id", "author_id", "client_message_id"),
        {"schema": "conversations"},
    )

    project_id: Mapped[str] = mapped_column(String(36), index=True)
    conversation_id: Mapped[str] = mapped_column(String(36), index=True)
    author_id: Mapped[str] = mapped_column(String(36))
    client_message_id: Mapped[str] = mapped_column(String(100))
    fingerprint: Mapped[str] = mapped_column(String(64))
    body: Mapped[str] = mapped_column(Text)
    references: Mapped[list] = mapped_column(JSONB, default=list)
    edited_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True))
    deleted_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True))


class MessageRevision(Entity, Base):
    __tablename__ = "message_revisions"
    __table_args__ = (
        UniqueConstraint("message_id", "message_revision"),
        {"schema": "conversations"},
    )

    project_id: Mapped[str] = mapped_column(String(36), index=True)
    message_id: Mapped[str] = mapped_column(String(36))
    message_revision: Mapped[int]
    author_id: Mapped[str] = mapped_column(String(36))
    body: Mapped[str] = mapped_column(Text)
    references: Mapped[list] = mapped_column(JSONB)


class PortalConversation(Entity, Base):
    __tablename__ = "portal_conversations"
    __table_args__ = {"schema": "conversations"}

    project_id: Mapped[str] = mapped_column(String(36), index=True)
    kind: Mapped[str] = mapped_column(String(32))
    title: Mapped[str] = mapped_column(String(200))
    history_mode: Mapped[str] = mapped_column(String(32))


class PortalMember(Entity, Base):
    __tablename__ = "portal_members"
    __table_args__ = (
        UniqueConstraint("conversation_id", "principal_id"),
        {"schema": "conversations"},
    )

    project_id: Mapped[str] = mapped_column(String(36), index=True)
    conversation_id: Mapped[str] = mapped_column(String(36), index=True)
    principal_id: Mapped[str] = mapped_column(String(36), index=True)
    active: Mapped[bool] = mapped_column(default=True)
    history_since: Mapped[datetime] = mapped_column(DateTime(timezone=True))
    joined_at: Mapped[datetime] = mapped_column(DateTime(timezone=True))
    last_read_id: Mapped[str | None] = mapped_column(String(36))


class PortalMessage(Entity, Base):
    __tablename__ = "portal_messages"
    __table_args__ = {"schema": "conversations"}

    project_id: Mapped[str] = mapped_column(String(36), index=True)
    conversation_id: Mapped[str] = mapped_column(String(36), index=True)
    author_id: Mapped[str] = mapped_column(String(36))
    body: Mapped[str] = mapped_column(Text)
    references: Mapped[list] = mapped_column(JSONB, default=list)
    edited_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True))
    deleted_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True))

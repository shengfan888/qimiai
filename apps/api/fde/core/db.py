from datetime import UTC, datetime
from importlib import import_module

from sqlalchemy import DateTime, Integer, String, create_engine
from sqlalchemy.orm import DeclarativeBase, Mapped, mapped_column, sessionmaker
from uuid6 import uuid7

from fde.core.config import settings


def new_id() -> str:
    return str(uuid7())


def utcnow() -> datetime:
    return datetime.now(UTC)


class Base(DeclarativeBase):
    pass


class Entity:
    id: Mapped[str] = mapped_column(String(36), primary_key=True, default=new_id)
    revision: Mapped[int] = mapped_column(Integer, default=1, nullable=False)
    created_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), default=utcnow)
    updated_at: Mapped[datetime] = mapped_column(
        DateTime(timezone=True), default=utcnow, onupdate=utcnow
    )


engine = create_engine(settings.database_url, pool_pre_ping=True, pool_size=10, max_overflow=10)
SessionLocal = sessionmaker(engine, expire_on_commit=False)

MODULES = ("identity", "access", "audit", "notifications", "processing", "projects",
           "requirements", "delivery", "conversations", "assets", "sync", "capture",
           "inbox", "ingestion", "search", "execution", "model_gateway", "plugins", "personas", "radar")


def load_models():
    for name in MODULES:
        import_module(f"fde.{name}.models")
    import_module("fde.projects.brief_models")

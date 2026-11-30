from sqlalchemy import BigInteger, DateTime, String, UniqueConstraint
from sqlalchemy.dialects.postgresql import JSONB
from sqlalchemy.orm import Mapped, mapped_column

from fde.core.db import Base, Entity


class CaptureSession(Entity, Base):
    __tablename__ = "sessions"
    __table_args__ = {"schema": "capture"}
    owner_id: Mapped[str] = mapped_column(String(36), index=True)
    device_id: Mapped[str | None] = mapped_column(String(36))
    label: Mapped[str] = mapped_column(String(255))
    utc_origin: Mapped[object] = mapped_column(DateTime(timezone=True))
    monotonic_origin_ns: Mapped[int] = mapped_column(BigInteger)
    state: Mapped[str] = mapped_column(String(20), default="active")
    stopped_at: Mapped[object | None] = mapped_column(DateTime(timezone=True))
    stop_reason: Mapped[str | None] = mapped_column(String(100))


class Track(Entity, Base):
    __tablename__ = "tracks"
    __table_args__ = (
        UniqueConstraint("session_id", "source_kind", name="capture_independent_source"),
        {"schema": "capture"},
    )
    session_id: Mapped[str] = mapped_column(String(36), index=True)
    source_kind: Mapped[str] = mapped_column(String(30))
    source_reference: Mapped[str] = mapped_column(String(255))
    encoding: Mapped[dict] = mapped_column(JSONB)
    timescale: Mapped[int] = mapped_column(BigInteger)
    state: Mapped[str] = mapped_column(String(20), default="recording")


class Segment(Entity, Base):
    __tablename__ = "segments"
    __table_args__ = (
        UniqueConstraint("track_id", "sequence", name="capture_segment_sequence"),
        {"schema": "capture"},
    )
    session_id: Mapped[str] = mapped_column(String(36), index=True)
    track_id: Mapped[str] = mapped_column(String(36), index=True)
    sequence: Mapped[int] = mapped_column(BigInteger)
    start_ns: Mapped[int] = mapped_column(BigInteger)
    end_ns: Mapped[int] = mapped_column(BigInteger)
    sha256: Mapped[str] = mapped_column(String(64))
    size: Mapped[int] = mapped_column(BigInteger)
    encoding: Mapped[dict] = mapped_column(JSONB)
    initialization_segment_id: Mapped[str | None] = mapped_column(String(36))
    state: Mapped[str] = mapped_column(String(30), default="sealed")
    local_durable: Mapped[bool] = mapped_column(default=True)
    asset_version_id: Mapped[str | None] = mapped_column(String(36))
    cloud_confirmed_at: Mapped[object | None] = mapped_column(DateTime(timezone=True))


class Gap(Entity, Base):
    __tablename__ = "gaps"
    __table_args__ = {"schema": "capture"}
    session_id: Mapped[str] = mapped_column(String(36), index=True)
    track_id: Mapped[str | None] = mapped_column(String(36))
    start_ns: Mapped[int] = mapped_column(BigInteger)
    end_ns: Mapped[int] = mapped_column(BigInteger)
    reason: Mapped[str] = mapped_column(String(80))
    detail: Mapped[str] = mapped_column(String(1000), default="")

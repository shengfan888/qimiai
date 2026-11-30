from datetime import datetime
from typing import Literal

from fastapi import Depends, Query
from pydantic import Field
from sqlalchemy import select

from fde.capture import service
from fde.capture.models import CaptureSession, Gap, Segment, Track
from fde.capture.responses import (
    CaptureGapOutput,
    CaptureSegmentOutput,
    CaptureSessionDetailOutput,
    CaptureSessionOutput,
    CaptureTrackOutput,
)
from fde.core.api import Context, Router, Schema, get_context, permission
from fde.core.responses import Page

router = Router(tags=["capture"])


class SessionCreate(Schema):
    label: str = Field(min_length=1, max_length=255)
    utc_origin: datetime
    monotonic_origin_ns: int = Field(ge=0, le=9223372036854775807)


class TrackCreate(Schema):
    source_kind: Literal["screen", "system_audio", "microphone", "camera"]
    source_reference: str = Field(min_length=1, max_length=255)
    encoding: dict
    timescale: int = Field(gt=0, le=1000000000)


class SegmentSeal(Schema):
    sequence: int = Field(ge=0, le=9223372036854775807)
    start_ns: int = Field(ge=0, le=9223372036854775807)
    end_ns: int = Field(gt=0, le=9223372036854775807)
    sha256: str = Field(pattern=r"^[a-fA-F0-9]{64}$")
    size: int = Field(gt=0, le=10 * 1024**3)
    encoding: dict
    initialization_segment_id: str | None = None
    local_durable: bool
    corrupt: bool = False


class CloudConfirm(Schema):
    version_id: str


class GapCreate(Schema):
    track_id: str | None = None
    start_ns: int = Field(ge=0, le=9223372036854775807)
    end_ns: int = Field(gt=0, le=9223372036854775807)
    reason: Literal["sleep", "permission_revoked", "disk_full", "source_closed", "device_removed", "encoder_failure", "crash", "missing_segment", "unknown"]
    detail: str = Field(default="", max_length=1000)


class Stop(Schema):
    reason: str = Field(min_length=1, max_length=100)


@router.post("/v1/capture/sessions", response_model=CaptureSessionOutput, response_model_exclude_unset=True, openapi_extra=permission("private.edit", "capture"))
def create(data: SessionCreate, ctx: Context = Depends(get_context)):
    return service.create(ctx, data)


@router.get("/v1/capture/sessions", response_model=Page[CaptureSessionOutput], response_model_exclude_unset=True, openapi_extra=permission("private.read", "capture"))
def sessions(limit: int = Query(50, ge=1, le=100), after: str | None = None,
             ctx: Context = Depends(get_context)):
    stmt = select(CaptureSession).where(CaptureSession.owner_id == ctx.actor.id)
    if after:
        stmt = stmt.where(CaptureSession.id > after)
    rows = ctx.db.scalars(stmt.order_by(CaptureSession.id).limit(limit + 1)).all()
    return {"items": [service.session_dict(row) for row in rows[:limit]],
            "next_cursor": rows[limit - 1].id if len(rows) > limit else None}


@router.get("/v1/capture/sessions/{session_id}", response_model=CaptureSessionDetailOutput, response_model_exclude_unset=True, openapi_extra=permission("private.read", "capture"))
def session(session_id: str, ctx: Context = Depends(get_context)):
    row = service.session(ctx.db, ctx.actor, session_id)
    return {**service.session_dict(row), "tracks": [service.track_dict(track) for track in ctx.db.scalars(select(Track).where(Track.session_id == row.id)).all()]}


@router.post("/v1/capture/sessions/{session_id}/tracks", response_model=CaptureTrackOutput, response_model_exclude_unset=True, openapi_extra=permission("private.edit", "capture"))
def track(session_id: str, data: TrackCreate, ctx: Context = Depends(get_context)):
    return service.create_track(ctx, session_id, data)


@router.post("/v1/capture/sessions/{session_id}/tracks/{track_id}/segments", response_model=CaptureSegmentOutput, response_model_exclude_unset=True, openapi_extra=permission("private.edit", "capture"))
def seal(session_id: str, track_id: str, data: SegmentSeal, ctx: Context = Depends(get_context)):
    return service.seal(ctx, session_id, track_id, data)


@router.get("/v1/capture/sessions/{session_id}/segments", response_model=Page[CaptureSegmentOutput], response_model_exclude_unset=True, openapi_extra=permission("private.read", "capture"))
def segments(session_id: str, limit: int = Query(100, ge=1, le=100), after: str | None = None,
             ctx: Context = Depends(get_context)):
    service.session(ctx.db, ctx.actor, session_id)
    stmt = select(Segment).where(Segment.session_id == session_id)
    if after:
        stmt = stmt.where(Segment.id > after)
    rows = ctx.db.scalars(stmt.order_by(Segment.id).limit(limit + 1)).all()
    return {"items": [service.segment_dict(row) for row in rows[:limit]],
            "next_cursor": rows[limit - 1].id if len(rows) > limit else None}


@router.post("/v1/capture/segments/{segment_id}/cloud-confirm", response_model=CaptureSegmentOutput, response_model_exclude_unset=True, openapi_extra=permission("private.edit", "capture"))
def confirm(segment_id: str, data: CloudConfirm, ctx: Context = Depends(get_context)):
    return service.cloud_confirm(ctx, segment_id, data.version_id)


@router.post("/v1/capture/sessions/{session_id}/gaps", response_model=CaptureGapOutput, response_model_exclude_unset=True, openapi_extra=permission("private.edit", "capture"))
def gap(session_id: str, data: GapCreate, ctx: Context = Depends(get_context)):
    return service.gap(ctx, session_id, data)


@router.get("/v1/capture/sessions/{session_id}/gaps", response_model=Page[CaptureGapOutput], response_model_exclude_unset=True, openapi_extra=permission("private.read", "capture"))
def gaps(session_id: str, limit: int = Query(100, ge=1, le=100), after: str | None = None,
         ctx: Context = Depends(get_context)):
    service.session(ctx.db, ctx.actor, session_id)
    stmt = select(Gap).where(Gap.session_id == session_id)
    if after:
        stmt = stmt.where(Gap.id > after)
    rows = ctx.db.scalars(stmt.order_by(Gap.id).limit(limit + 1)).all()
    return {"items": [{key: getattr(row, key) for key in ("id", "revision", "track_id", "start_ns", "end_ns", "reason", "detail")} for row in rows[:limit]],
            "next_cursor": rows[limit - 1].id if len(rows) > limit else None}


@router.post("/v1/capture/sessions/{session_id}/stop", response_model=CaptureSessionOutput, response_model_exclude_unset=True, openapi_extra=permission("private.edit", "capture"))
def stop(session_id: str, data: Stop, ctx: Context = Depends(get_context)):
    return service.stop(ctx, session_id, data.reason)

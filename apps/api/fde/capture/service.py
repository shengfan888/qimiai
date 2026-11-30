from sqlalchemy import select

from fde.access.service import authorize
from fde.capture.models import CaptureSession, Gap, Segment, Track
from fde.core.db import utcnow
from fde.core.errors import Problem


def material_version_query(actor):
    """Track blobs belong to one capture material instead of separate library cards."""
    return select(Segment.asset_version_id).join(CaptureSession,
        CaptureSession.id == Segment.session_id).where(CaptureSession.owner_id == actor.id,
            Segment.asset_version_id.is_not(None))


def session(db, actor, session_id, *, lock=False):
    stmt = select(CaptureSession).where(CaptureSession.id == session_id)
    row = db.scalar((stmt.with_for_update() if lock else stmt)
                    .execution_options(populate_existing=lock))
    if row is None:
        raise Problem(404, "capture_not_found", "Capture session not found.")
    authorize(db, actor, "private.read", audience="private", owner_id=row.owner_id)
    if row.device_id and getattr(actor, "device_id", None) and row.device_id != actor.device_id:
        raise Problem(403, "capture_device_mismatch", "This capture belongs to another device.")
    return row


def session_dict(row):
    return {key: getattr(row, key) for key in (
        "id", "revision", "label", "state", "utc_origin", "monotonic_origin_ns", "stopped_at", "stop_reason"
    )}


def track_dict(row):
    return {key: getattr(row, key) for key in (
        "id", "revision", "session_id", "source_kind", "source_reference", "encoding", "timescale", "state"
    )}


def segment_dict(row):
    return {**{key: getattr(row, key) for key in (
        "id", "revision", "session_id", "track_id", "sequence", "start_ns", "end_ns", "sha256",
        "size", "encoding", "initialization_segment_id", "state", "asset_version_id", "cloud_confirmed_at"
    )}, "local_cleanup_allowed": row.state == "cloud_confirmed" and row.cloud_confirmed_at is not None}


def create(ctx, data):
    ctx.require("private.edit", audience="private", owner_id=ctx.actor.id)
    if data.utc_origin.tzinfo is None:
        raise Problem(422, "timezone_required", "UTC origin must include a timezone.")
    row = CaptureSession(owner_id=ctx.actor.id, device_id=getattr(ctx.actor, "device_id", None),
                         label=data.label, utc_origin=data.utc_origin,
                         monotonic_origin_ns=data.monotonic_origin_ns, state="active")
    ctx.db.add(row)
    ctx.db.flush()
    ctx.audit("capture.started", None, row.id)
    return session_dict(row)


def create_track(ctx, session_id, data):
    capture = session(ctx.db, ctx.actor, session_id, lock=True)
    if capture.state != "active":
        raise Problem(409, "capture_not_active", "Tracks can only be added to an active session.")
    existing = ctx.db.scalar(select(Track).where(Track.session_id == capture.id, Track.source_kind == data.source_kind))
    if existing:
        raise Problem(409, "capture_track_exists", "Each source has one independent track in a session.")
    row = Track(session_id=capture.id, source_kind=data.source_kind, source_reference=data.source_reference,
                encoding=data.encoding, timescale=data.timescale, state="recording")
    ctx.db.add(row)
    ctx.db.flush()
    return track_dict(row)


def seal(ctx, session_id, track_id, data):
    from fde.inbox.service import refresh_capture_item

    capture = session(ctx.db, ctx.actor, session_id, lock=True)
    track = ctx.db.scalar(select(Track).where(Track.id == track_id, Track.session_id == session_id).with_for_update())
    if track is None:
        raise Problem(404, "capture_track_not_found", "Capture track not found.")
    if data.end_ns <= data.start_ns or not data.local_durable:
        raise Problem(422, "segment_not_sealed", "A sealed segment must have durable local bytes and increasing media time.")
    previous = ctx.db.scalar(select(Segment).where(Segment.track_id == track_id).order_by(Segment.sequence.desc()).limit(1))
    if previous and (data.sequence <= previous.sequence or data.start_ns < previous.end_ns):
        raise Problem(409, "segment_order", "Segments must have increasing sequence and nonoverlapping media times.")
    if data.initialization_segment_id:
        dependency = ctx.db.get(Segment, data.initialization_segment_id)
        if dependency is None or dependency.track_id != track_id or dependency.state == "corrupt":
            raise Problem(422, "segment_initialization", "Initialization must reference an intact earlier segment of this track.")
    row = Segment(session_id=session_id, track_id=track_id, sequence=data.sequence,
                  start_ns=data.start_ns, end_ns=data.end_ns, sha256=data.sha256.lower(), size=data.size,
                  encoding=data.encoding, initialization_segment_id=data.initialization_segment_id,
                  state="corrupt" if data.corrupt else "sealed", local_durable=True)
    ctx.db.add(row)
    ctx.db.flush()
    refresh_capture_item(ctx, capture)
    ctx.emit("capture.segment_sealed", None, row.id, row.revision,
             audience="private", owner_id=ctx.actor.id, payload={"session_id": session_id, "track_id": track_id})
    return segment_dict(row)


def cloud_confirm(ctx, segment_id, version_id):
    from fde.assets.service import get_version
    from fde.inbox.service import capture_segment_confirmed

    row = ctx.db.get(Segment, segment_id)
    if row is None:
        raise Problem(404, "capture_segment_not_found", "Capture segment not found.")
    capture = session(ctx.db, ctx.actor, row.session_id, lock=True)
    row = ctx.db.scalar(select(Segment).where(Segment.id == segment_id).with_for_update()
                        .execution_options(populate_existing=True))
    ctx.version(row)
    if row.state == "corrupt":
        raise Problem(409, "corrupt_segment", "A corrupt tail cannot be marked successfully captured.")
    version = get_version(ctx.db, ctx.actor, version_id)
    if (version["sha256"] != row.sha256 or version["size"] != row.size
            or version["owner_id"] != capture.owner_id or version["audience"] != "private"):
        raise Problem(409, "capture_content_mismatch", "Cloud bytes must match this private sealed segment's hash and size.")
    if row.initialization_segment_id:
        dependency = ctx.db.get(Segment, row.initialization_segment_id)
        if dependency is None or dependency.state != "cloud_confirmed":
            raise Problem(409, "initialization_not_uploaded", "Confirm the initialization dependency before its media fragments.")
    if row.state == "cloud_confirmed" and row.asset_version_id != version_id:
        raise Problem(409, "capture_confirmation_immutable", "A cloud confirmation cannot be replaced.")
    row.asset_version_id, row.state, row.cloud_confirmed_at = version_id, "cloud_confirmed", utcnow()
    row.revision += 1
    ctx.db.flush()
    capture_segment_confirmed(ctx, capture, version_id)
    ctx.audit("capture.cloud_confirmed", None, row.id)
    return segment_dict(row)


def gap(ctx, session_id, data):
    from fde.inbox.service import refresh_capture_item

    capture = session(ctx.db, ctx.actor, session_id, lock=True)
    if data.end_ns <= data.start_ns:
        raise Problem(422, "gap_time", "Gap end must be later than its start.")
    if data.track_id:
        track = ctx.db.get(Track, data.track_id)
        if track is None or track.session_id != session_id:
            raise Problem(404, "capture_track_not_found", "Capture track not found.")
    row = Gap(session_id=session_id, track_id=data.track_id, start_ns=data.start_ns,
              end_ns=data.end_ns, reason=data.reason, detail=data.detail)
    ctx.db.add(row)
    ctx.db.flush()
    refresh_capture_item(ctx, capture)
    ctx.emit("capture.gap", None, row.id, row.revision, audience="private", owner_id=ctx.actor.id,
             payload={"session_id": session_id, "reason": data.reason})
    return {key: getattr(row, key) for key in ("id", "revision", "track_id", "start_ns", "end_ns", "reason", "detail")}


def stop(ctx, session_id, reason):
    from fde.inbox.service import ensure_capture_item

    row = session(ctx.db, ctx.actor, session_id, lock=True)
    ctx.version(row)
    if row.state != "active":
        if row.stop_reason != reason:
            raise Problem(409, "capture_already_stopped", "This capture has already stopped with another reason.")
        ensure_capture_item(ctx, row)
        return session_dict(row)
    row.state, row.stop_reason, row.stopped_at = "stopped", reason, utcnow()
    row.revision += 1
    for track in ctx.db.scalars(select(Track).where(Track.session_id == row.id)):
        track.state = "stopped"
        track.revision += 1
    ctx.audit("capture.stopped", None, row.id)
    ensure_capture_item(ctx, row)
    return session_dict(row)


def confirmed_version_ids(db, actor, session_id):
    session(db, actor, session_id)
    return list(db.scalars(select(Segment.asset_version_id).where(
        Segment.session_id == session_id, Segment.state == "cloud_confirmed",
        Segment.asset_version_id.is_not(None))))


def sessions_for_versions(db, actor, version_ids):
    return list(db.scalars(select(Segment.session_id).join(
        CaptureSession, CaptureSession.id == Segment.session_id).where(
            CaptureSession.owner_id == actor.id, Segment.asset_version_id.in_(version_ids),
            Segment.state == "cloud_confirmed")).unique())


def inbox_capture_details(db, capture):
    segments = list(db.scalars(select(Segment).where(Segment.session_id == capture.id)))
    has_gap = db.scalar(select(Gap.id).where(Gap.session_id == capture.id).limit(1)) is not None
    complete = capture.state == "stopped" and segments and all(row.state == "cloud_confirmed" for row in segments)
    completeness = "partial" if has_gap or any(row.state == "corrupt" for row in segments) else "complete" if complete else "unknown"
    screen = db.scalar(select(Track.id).where(Track.session_id == capture.id, Track.source_kind == "screen").limit(1))
    return {"completeness": completeness, "capture_mode": "screen" if screen else "audio"}


def validate_media_anchor(db, actor, version_id, session_id, track_id, start_ms, end_ms):
    from fde.assets.service import get_version

    session(db, actor, session_id)
    get_version(db, actor, version_id)
    track = db.get(Track, track_id)
    if track is None or track.session_id != session_id:
        raise Problem(404, "capture_track_not_found", "Capture track not found.")
    segment = db.scalar(select(Segment).where(Segment.session_id == session_id,
                        Segment.track_id == track_id, Segment.asset_version_id == version_id,
                        Segment.state == "cloud_confirmed"))
    if segment is None:
        raise Problem(409, "capture_anchor_unconfirmed", "The version is not a confirmed segment of this track.")
    if start_ms < 0 or end_ms <= start_ms or end_ms * 1000000 > segment.end_ns - segment.start_ns:
        raise Problem(422, "capture_anchor_range", "Media anchors must fit within the confirmed segment duration.")
    return {"session_id": session_id, "track_id": track_id, "segment_id": segment.id,
            "version_id": version_id, "start_ms": start_ms, "end_ms": end_ms,
            "session_start_ns": segment.start_ns + start_ms * 1000000,
            "session_end_ns": segment.start_ns + end_ms * 1000000}

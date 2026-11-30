"""Public response DTOs; fields mirror the domain's authorized wire projection."""
from datetime import datetime

from fde.core.responses import (
    JsonObject,
    Output,
)


class CaptureSessionOutput(Output):
    id: str
    revision: int
    label: str
    state: str
    utc_origin: datetime
    monotonic_origin_ns: int
    stopped_at: datetime | None
    stop_reason: str | None


class CaptureTrackOutput(Output):
    id: str
    revision: int
    session_id: str
    source_kind: str
    source_reference: str
    encoding: JsonObject
    timescale: int
    state: str


class CaptureSegmentOutput(Output):
    id: str
    revision: int
    session_id: str
    track_id: str
    sequence: int
    start_ns: int
    end_ns: int
    sha256: str
    size: int
    encoding: JsonObject
    initialization_segment_id: str | None
    state: str
    asset_version_id: str | None
    cloud_confirmed_at: datetime | None


    local_cleanup_allowed: bool

class CaptureSessionDetailOutput(CaptureSessionOutput):
    tracks: list[CaptureTrackOutput]



class CaptureGapOutput(Output):
    id: str
    revision: int
    track_id: str | None
    start_ns: int
    end_ns: int
    reason: str
    detail: str

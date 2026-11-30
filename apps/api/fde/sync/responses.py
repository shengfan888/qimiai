"""Public response DTOs; fields mirror the domain's authorized wire projection."""
from datetime import datetime

from fde.assets.responses import AssetOutput
from fde.core.responses import (
    JsonObject,
    Output,
    Page,
)


class SyncRootOutput(Output):
    id: str
    revision: int
    project_id: str
    device_id: str
    root_fingerprint: str
    writer_id: str
    status: str
    accepted_cursor: int
    baseline_ready: bool
    exclusions: list[str]


class SyncBaselineOutput(Page[AssetOutput]):
    snapshot_id: str
    baseline_token: str
    cursor: int
    expires_at: datetime
    root_revision: int

class SyncOperationOutput(Output):
    id: str
    state: str
    revision: int

class SyncChangeOutput(Output):
    id: str
    position: int
    kind: str
    asset_id: str
    payload: JsonObject

class SyncChangesOutput(Output):
    items: list[SyncChangeOutput]
    cursor: int
    next_cursor: int | None
    server_cursor: int
    retention_days: int


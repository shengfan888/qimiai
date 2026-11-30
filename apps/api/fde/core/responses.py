"""Shared wire types. Domain responses explicitly select their public fields."""

from datetime import datetime
from typing import Annotated, Generic, Literal, TypeVar

from pydantic import BaseModel, ConfigDict, Field

from fde.core.config import settings

T = TypeVar("T")
Role = Literal["owner", "editor", "viewer", "customer_submitter", "customer_confirmer"]
Audience = Literal["internal", "private", "customer"]
# Pydantic's built-in JsonValue exports an empty schema in this pinned release.
# This recursive JSON union is explicit in OpenAPI and in generated clients.
type JsonValue = str | int | float | bool | None | list[JsonValue] | dict[str, JsonValue]
# Extension data remains JSON rather than Python Any. Business fields use named DTOs.
JsonObject = Annotated[dict[str, JsonValue], Field(max_length=settings.max_request_bytes,
    json_schema_extra={"x-json-extension": True,
                       "x-max-encoded-bytes": settings.max_request_bytes})]


class Output(BaseModel):
    model_config = ConfigDict(extra="forbid")


class EntityOutput(Output):
    id: str
    revision: int
    created_at: datetime
    updated_at: datetime


class Items(Output, Generic[T]):
    items: list[T]


class Page(Items[T], Generic[T]):
    next_cursor: str | None


class PrincipalSummary(Output):
    id: str
    kind: Literal["internal", "customer"]
    display_name: str
    email: str


class MemberOption(Output):
    id: str
    display_name: str
    kind: Literal["internal", "customer"]
    role: Role | None
    membership_id: str | None
    active: bool


class EvidenceLocator(Output):
    kind: Literal["text", "page", "paragraph", "table_cell", "cell", "slide_text", "slide_table_cell", "time", "image", "file"]
    part: str | None = None
    page: int | None = None
    line: int | None = None
    character_start: int | None = None
    character_end: int | None = None
    paragraph: int | None = None
    table: int | None = None
    row: int | None = None
    column: int | None = None
    column_span: int | None = None
    cell_paragraph: int | None = None
    sheet: str | None = None
    cell: str | None = None
    value_type: str | None = None
    cached_formula_result: bool | None = None
    slide: int | None = None
    shape_id: str | None = None
    start_ms: int | None = None
    end_ms: int | None = None
    processing_result_id: str | None = None


class EvidenceSpanOutput(Output):
    text: str
    location: EvidenceLocator


class ValidationIssue(Output):
    location: list[str | int]
    code: str


class ProblemOutput(Output):
    type: str
    status: int
    code: str
    detail: str
    correlation_id: str | None
    errors: list[ValidationIssue] | None = None
    current_revision: int | None = None
    minimum_cursor: int | None = None
    current_cursor: int | None = None
    current_version: str | None = None
    asset_id: str | None = None
    floor_position: int | None = None


class HealthOutput(Output):
    status: Literal["ok", "ready"]


class JobOperationsOutput(Output):
    dead_count: int
    expired_lease_count: int
    retry_wait_count: int
    oldest_unfinished_at: datetime | None


class EventOperationsOutput(Output):
    oldest_pending_at: datetime | None
    oldest_pending_age_seconds: float | None
    last_dispatch_delay_seconds: float | None


class ExecutionOperationsOutput(Output):
    registered_count: int
    waiting_for_person_count: int
    needs_confirmation_count: int
    unknown_count: int
    last_observed_at: datetime | None


class RecordingTrackStatusOutput(Output):
    kind: Literal['screen', 'system_audio', 'microphone', 'camera']
    rms: float | None
    seconds_since_sample: float | None
    seconds_since_write: float | None
    stalled: bool


class DeviceObservationOutput(Output):
    received_at: datetime
    agent_running: bool
    pending_operations: int
    sync_conflict_count: int | None = Field(ge=0,
        description="Persistent conflict records reported by this device for its current account, including preserved history; null means unknown.")
    oldest_pending_at: datetime | None
    disk_available_bytes: int | None
    recording_state: Literal['prepared', 'recording', 'paused', 'stopped', 'interrupted']
    recording_tracks: list[RecordingTrackStatusOutput] = Field(max_length=8)
    pending_recording_duration_ms: int | None


class DeviceOperationsItem(Output):
    id: str
    name: str
    credential_state: Literal['valid', 'revoked', 'expired', 'identity_inactive']
    expires_at: datetime
    last_seen_at: datetime | None
    online_status: Literal['online', 'offline', 'unreported']
    report_status: Literal['current', 'stale', 'unreported']
    observation: DeviceObservationOutput | None


class DeviceOperationsOutput(Output):
    registered_count: int
    valid_credentials_count: int
    revoked_count: int
    expired_count: int
    online_count: int
    current_report_count: int
    stale_report_count: int
    unreported_count: int
    items: list[DeviceOperationsItem] = Field(max_length=100)
    has_more: bool


class ProviderReportItem(Output):
    id: str
    device_id: str
    provider: str
    cli_version: str
    reported_at: datetime
    report_state: Literal['reported', 'stale', 'inactive', 'missing_capability']
    capability_count: int
    supports_agent_thread: bool
    assurance: Literal['registered_device_report']
    version_matrix_status: Literal['unreported']


class ProviderReportsOutput(Output):
    registered_count: int
    fresh_count: int
    stale_count: int
    inactive_count: int
    missing_capability_count: int
    freshness_hours: Literal[24]
    items: list[ProviderReportItem] = Field(max_length=100)
    has_more: bool


class SyncOperationsItem(Output):
    id: str
    project_id: str
    device_id: str
    state: str
    accepted_cursor: int
    server_cursor: int | None
    minimum_cursor: int | None
    baseline_ready: bool
    behind_by: int | None
    updated_at: datetime


class SyncOperationsOutput(Output):
    registered_roots_count: int
    active_roots_count: int
    lagging_roots_count: int
    baseline_required_count: int
    operations_without_result_count: int
    oldest_operation_without_result_at: datetime | None
    conflict_count: int | None = Field(ge=0,
        description="Sum from current reports of valid devices that report this field. Includes preserved history; null means no current measured value, not zero.")
    conflict_status: Literal['current', 'stale', 'unreported']
    conflict_reported_device_count: int
    conflict_stale_device_count: int
    conflict_unreported_device_count: int
    conflict_oldest_report_at: datetime | None
    items: list[SyncOperationsItem] = Field(max_length=100)
    has_more: bool


class CaptureOperationsOutput(Output):
    registered_sessions_count: int
    sessions_reported_active_count: int
    registered_tracks_count: int
    tracks_reported_recording_count: int
    reported_gaps_count: int
    reported_gap_track_milliseconds: int
    unconfirmed_registered_segments_count: int
    unconfirmed_registered_bytes: int
    unconfirmed_registered_track_milliseconds: int
    corrupt_registered_segments_count: int
    oldest_unconfirmed_registered_at: datetime | None
    last_registration_at: datetime | None


class ReportedTokenUsage(Output):
    tokens: int | None
    reported_invocations: int


class ModelUsageOperationsOutput(Output):
    window_start: datetime
    invocation_count: int
    sent_count: int
    succeeded_count: int
    unknown_count: int
    reconciled_count: int
    prompt: ReportedTokenUsage
    completion: ReportedTokenUsage
    total: ReportedTokenUsage


class StorageOperationsOutput(Output):
    registered_assets_count: int
    registered_versions_count: int
    registered_version_bytes: int
    retained_unique_blob_count: int
    retained_unique_blob_bytes: int
    versions_created_24h_count: int
    version_bytes_created_24h: int
    measurement: Literal['database_metadata']
    physical_storage_bytes: int | None
    physical_storage_status: Literal['unreported']


class ClientTelemetryOutput(Output):
    freshness_seconds: Literal[120]
    disk_pressure_status: Literal['unreported']
    source_delay_seconds: float | None
    source_delay_status: Literal['unreported']
    v42_credits_used: float | None
    v42_usage_status: Literal['unreported']


class OperationsStatusOutput(Output):
    jobs: dict[str, int]
    outbox_pending: int
    last_event_at: datetime | None
    oldest_queued_at: datetime | None
    generation: int
    recovery_mode: bool
    sampled_at: datetime
    runtime_generation: int | None
    deployment_fenced: bool
    job_queue: JobOperationsOutput
    events: EventOperationsOutput
    executions: ExecutionOperationsOutput
    devices: DeviceOperationsOutput
    provider_reports: ProviderReportsOutput
    sync: SyncOperationsOutput
    capture: CaptureOperationsOutput
    model_usage: ModelUsageOperationsOutput
    storage: StorageOperationsOutput
    client_telemetry: ClientTelemetryOutput

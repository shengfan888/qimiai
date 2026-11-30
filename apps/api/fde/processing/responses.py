"""Job envelopes are transport values, distinct from workflow-specific business DTOs."""
from datetime import datetime

from fde.core.responses import JsonObject, Output


class ParseJobPayload(Output):
    version_id: str


class ModelJobPayload(ParseJobPayload):
    purpose: str
    provider: str
    model: str
    generation_id: str | None
    pages: list[int] | None


class ReindexJobPayload(Output):
    project_id: str
    index_version: str
    config: JsonObject | None


class JobOutput(Output):
    id: str
    kind: str
    project_id: str | None
    actor_id: str
    payload: ParseJobPayload | ModelJobPayload | ReindexJobPayload
    state: str
    queue: str
    attempts: int
    max_attempts: int
    lease_token: str | None
    lease_until: datetime | None
    generation: int | None
    result: JsonObject | None
    error_code: str | None


class JobSummaryOutput(Output):
    id: str
    kind: str
    state: str
    attempts: int
    error_code: str | None
    revision: int


class JobCancelledOutput(Output):
    id: str
    state: str


class WorkflowStatusOutput(Output):
    id: str
    state: str
    attempts: int
    max_attempts: int
    error_code: str | None

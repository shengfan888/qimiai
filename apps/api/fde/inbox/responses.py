"""Public response DTOs; fields mirror the domain's authorized wire projection."""
from datetime import datetime
from typing import Literal

from fde.core.responses import (
    JsonObject,
    Output,
)


class InboxItemOutput(Output):
    id: str
    revision: int
    owner_id: str
    title: str
    source_kind: str
    source_reference: str | None
    source_time: datetime | None
    completeness: str
    asset_version_id: str | None
    capture_session_id: str | None
    state: str
    created_at: datetime


    audience: Literal['private']
    metadata: JsonObject
    continuous_capture: bool
    project_ids: list[str]



class ProjectCandidateOutput(Output):
    id: str
    revision: int
    project_id: str
    classification: str
    reason: str
    confirmed: bool
    suggested_by: str


class InboxItemDetailOutput(InboxItemOutput):
    candidates: list[ProjectCandidateOutput]

class CandidateChangeOutput(ProjectCandidateOutput):
    item_revision: int
    audience: Literal['private']


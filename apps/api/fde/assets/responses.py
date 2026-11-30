"""Public response DTOs; fields mirror the domain's authorized wire projection."""
from datetime import datetime
from typing import Literal

from fde.core.responses import (
    Audience,
    Output,
)


class AssetOutput(Output):
    id: str
    revision: int
    project_id: str | None
    filename: str
    path: str
    audience: str
    owner_id: str
    current_version_id: str | None
    status: str
    created_at: datetime
    updated_at: datetime
    expires_at: datetime | None
    retain_until: datetime | None
    retention_reason: str | None
    deletion_reason: str | None
    erasure_state: str


class UploadOutput(Output):
    id: str
    revision: int
    project_id: str | None
    asset_id: str | None
    filename: str
    expected_size: int
    status: str
    base_version_id: str | None
    expires_at: datetime
    failure_code: str | None
    committed_version_id: str | None


    part_size: int
    part_count: int

class UploadCompleteOutput(UploadOutput):
    job_id: str

class SignedPartOutput(Output):
    url: str
    method: Literal['PUT']
    expires_in: int
    part_number: int
    size: int
    headers: dict[str, str]

class AssetVersionOutput(Output):
    id: str
    asset_id: str
    project_id: str | None
    sha256: str
    size: int
    filename: str
    media_type: str
    audience: Audience
    owner_id: str
    revision: int
    display_filename: str
    asset_revision: int | None = None


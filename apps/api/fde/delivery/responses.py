"""Public response DTOs; fields mirror the domain's authorized wire projection."""
from datetime import datetime
from typing import Literal

from fde.core.responses import (
    Output,
)
from fde.projects.responses import MilestoneOutput
from fde.requirements.responses import CommitOutput


class FixedFileOutput(Output):
    id: str
    asset_id: str
    sha256: str
    size: int
    filename: str

class FixedRequirementOutput(Output):
    id: str
    requirement_id: str
    version: int
    title: str

class DraftManifestOutput(Output):
    asset_version_ids: list[str]
    commits: list[CommitOutput]
    requirement_version_ids: list[str]

class FrozenManifestOutput(Output):
    files: list[FixedFileOutput]
    commits: list[CommitOutput]
    requirements: list[FixedRequirementOutput]



class ReleaseOutput(Output):
    id: str
    revision: int
    project_id: str
    title: str
    notes: str
    state: str
    manifest: DraftManifestOutput | FrozenManifestOutput
    manifest_sha256: str | None
    audience_principal_ids: list[str]
    frozen_at: datetime | None
    published_at: datetime | None


class PortalReleaseOutput(Output):
    id: str
    revision: int
    project_id: str
    title: str
    notes: str
    state: str
    manifest: FrozenManifestOutput
    manifest_sha256: str
    published_at: datetime


class PortalProjectOutput(Output):
    id: str
    revision: int
    name: str
    status: str
    summary: str
    milestones: list[MilestoneOutput]
    published_at: datetime


class PortalRequirementOutput(Output):
    id: str
    revision: int
    project_id: str
    requirement_id: str
    version: int
    title: str
    description: str
    state: str
    published_at: datetime
    confirmed_by: str | None
    confirmed_at: datetime | None


class PortalClarificationOutput(Output):
    id: str
    revision: int
    project_id: str
    submission_id: str
    author_id: str
    body: str
    audience: Literal['customer']
    created_at: datetime



class PortalSubmissionOutput(Output):
    id: str
    revision: int
    project_id: str
    author_id: str
    title: str
    body: str
    asset_version_ids: list[str]
    clarifications: list[PortalClarificationOutput]
    duplicate_of: str | None
    material_request_id: str | None
    state: str
    created_at: datetime


class PortalContactOutput(Output):
    id: str
    revision: int
    display_name: str


class PortalMaterialRequestOutput(Output):
    id: str
    revision: int
    project_id: str
    title: str
    instructions: str
    state: str


class AcceptanceOutput(Output):
    id: str
    revision: int
    release_id: str
    manifest_sha256: str
    principal_id: str
    decision: str
    comment: str
    created_at: datetime


class PortalAcceptanceOutput(Output):
    id: str
    revision: int
    release_id: str
    manifest_sha256: str
    principal_id: str
    decision: Literal['accept', 'reject']
    comment: str
    created_at: datetime


class ReleaseDetailOutput(ReleaseOutput):
    acceptance: AcceptanceOutput | None


class PortalReleaseDetailOutput(PortalReleaseOutput):
    acceptance: PortalAcceptanceOutput | None


class ReleaseAcceptanceOutput(Output):
    release: PortalReleaseOutput
    acceptance: AcceptanceOutput


class PortalProjectDetailOutput(PortalProjectOutput):
    my_role: Literal['customer_submitter', 'customer_confirmer']


"""Public response DTOs; fields mirror the domain's authorized wire projection."""
from datetime import datetime
from typing import Literal

from fde.core.responses import (
    JsonObject,
    Output,
)


class CommitOutput(Output):
    repo_id: str
    remote: str
    commit_sha: str



class SubmissionOutput(Output):
    id: str
    revision: int
    project_id: str
    author_id: str
    title: str
    body: str
    asset_version_ids: list[str]
    duplicate_of: str | None
    material_request_id: str | None
    origin: str
    created_at: datetime


class RequirementVersionOutput(Output):
    id: str
    revision: int
    project_id: str
    requirement_id: str
    version: int
    title: str
    description: str
    state: str
    submission_id: str | None
    evidence: list[JsonObject]
    source_run_id: str | None
    created_by: str
    created_at: datetime


class TaskOutput(Output):
    id: str
    revision: int
    project_id: str
    requirement_version_id: str | None
    title: str
    description: str
    state: str
    blocked_reason: str | None
    assignee_id: str | None
    asset_version_ids: list[str]
    commits: list[CommitOutput]
    source_run_id: str | None
    created_at: datetime


class ScopeChangeOutput(Output):
    id: str
    revision: int
    project_id: str
    from_version_id: str
    to_version_id: str
    reason: str
    evidence: list[JsonObject]
    state: str
    decided_by: str | None
    created_at: datetime


class ClarificationOutput(Output):
    id: str
    revision: int
    author_id: str
    body: str
    audience: str
    created_at: datetime


class ClarificationCreatedOutput(ClarificationOutput):
    project_id: str
    submission_id: str
    submission_revision: int

class RequirementConfirmationOutput(Output):
    id: str
    kind: Literal['team', 'customer']
    principal_id: str
    requirement_version_id: str
    created_at: datetime

class RequirementDetailOutput(RequirementVersionOutput):
    confirmations: list[RequirementConfirmationOutput]
    published_at: datetime | None



class MaterialRequestOutput(Output):
    id: str
    revision: int
    project_id: str
    title: str
    instructions: str
    state: str

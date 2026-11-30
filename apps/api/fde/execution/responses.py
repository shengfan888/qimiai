"""Public response DTOs; fields mirror the domain's authorized wire projection."""
from datetime import datetime
from typing import Literal

from fde.core.responses import (
    EntityOutput,
    Output,
)


class AgentSessionMessageOutput(Output):
    id: str
    role: Literal["user", "assistant", "tool", "error", "system"]
    text: str
    created_at: datetime | None


class AgentSessionOutput(EntityOutput):
    owner_id: str
    device_id: str
    project_id: str | None
    title: str
    agent: Literal["claude", "codex", "antigravity", "dsh", "pi"]
    workspace_label: str
    state: str
    archived: bool
    role_name: str | None
    model: str | None
    effort: str | None
    local_updated_at: datetime
    sync_sequence: int
    message_count: int
    incremental: bool


class AgentSessionDetailOutput(AgentSessionOutput):
    messages: list[AgentSessionMessageOutput]
    next_cursor: str | None = None


class AgentTurnOutput(Output):
    id: str
    sequence: int
    role: Literal["user", "assistant", "tool", "error", "system"]
    text: str
    created_at: datetime | None
    final: bool
    last_sync_sequence: int


class AgentTurnSyncOutput(Output):
    session: AgentSessionOutput
    accepted_sync_sequence: int
    message_ids: list[str]


class ArtifactOutput(EntityOutput):
    owner_id: str
    project_id: str | None
    session_id: str
    message_id: str
    title: str
    kind: Literal["document", "code_diff", "preview", "text"]
    audience: Literal["private"]
    asset_version_id: str | None


class ArtifactDetailOutput(ArtifactOutput):
    preview_url: str | None
    content: str | None
    asset_download_path: str | None


class ArtifactSourceOutput(Output):
    session: AgentSessionOutput
    message: AgentTurnOutput


class WorkspaceBindingOutput(Output):
    project_id: str
    owner_id: str
    provider: str
    computer: str
    workspace: str
    profile: str
    team: str
    repository_remote: str
    repository_id: str
    terminal_isolation: bool
    active: bool
    id: str
    revision: int
    created_at: datetime
    updated_at: datetime


class ProviderIdentityOutput(Output):
    owner_id: str
    device_id: str
    provider: str
    account: str
    team: str
    profile: str
    cli_version: str
    executable_sha256: str
    capabilities: list[str]
    verified_at: datetime
    active: bool
    id: str
    revision: int
    created_at: datetime
    updated_at: datetime


class ProviderIdentityReportOutput(ProviderIdentityOutput):
    assurance: Literal['registered_device_report']



class ExecutionRunOutput(Output):
    project_id: str
    task_id: str
    owner_id: str
    device_id: str
    binding_id: str
    provider: str
    agent: str
    state: str
    terminal_id: str | None
    branch: str
    expires_at: datetime
    last_observed_at: datetime | None
    needs_confirmation: bool
    generation: int
    id: str
    revision: int
    created_at: datetime
    updated_at: datetime


class CodeLinkOutput(Output):
    project_id: str
    binding_id: str
    task_id: str | None
    commit_sha: str
    branch: str | None
    pull_request: int | None
    state: str
    id: str
    revision: int
    created_at: datetime
    updated_at: datetime


class ExecutionBriefOutput(Output):
    run_id: str
    text: str
    sha256: str
    policy_revision: int
    requires_native_preview: Literal[True]
    expires_at: datetime

class GitWebhookCreatedOutput(Output):
    created: int

class GitWebhookIgnoredOutput(Output):
    ignored: Literal[True]


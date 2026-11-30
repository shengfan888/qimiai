from typing import Literal

from fde.core.responses import EntityOutput, EvidenceLocator, Output
from fde.processing.responses import WorkflowStatusOutput


class PluginManifestOutput(Output):
    id: str
    version: str
    input_schema: dict[str, str]
    output_schema: dict[str, str]
    permissions: list[str]
    max_assets: int
    max_input_chars: int
    max_candidates: int
    timeout_seconds: int
    writes_business_data: Literal[False]


class CandidateEvidenceOutput(Output):
    version_id: str
    locator: EvidenceLocator


class RequirementCandidateOutput(Output):
    title: str
    description: str
    evidence: list[CandidateEvidenceOutput]


class AgentResultMetadataOutput(Output):
    rerun_of: str | None = None
    provider: str | None = None
    model: str | None = None
    is_fixture: bool | None = None
    usage: dict[str, int] | None = None
    invocation_id: str | None = None
    input_sha256: str | None = None


class AgentRunOutput(EntityOutput):
    project_id: str
    owner_id: str
    plugin: str
    plugin_version: str
    provider: str
    model: str
    version_ids: list[str]
    state: str
    candidates: list[RequirementCandidateOutput]
    result_metadata: AgentResultMetadataOutput
    job_id: str | None


class AgentRunDetailOutput(AgentRunOutput):
    job: WorkflowStatusOutput | None


class AgentComparisonOutput(Output):
    left: AgentRunDetailOutput
    right: AgentRunDetailOutput
    same_processed_input: bool
    same_candidates: bool
    confirmed_facts_unchanged: Literal[True]


class AgentCancelledOutput(Output):
    id: str
    state: str
    revision: int


class CandidateConfirmationOutput(EntityOutput):
    run_id: str
    candidate_index: int
    requirement_version_id: str
    task_id: str
    actor_id: str

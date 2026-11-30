from datetime import datetime
from typing import Literal

from fde.core.responses import Output


class DefaultAIPolicyOutput(Output):
    project_id: str
    revision: int
    allowed_providers: list[str]
    allowed_regions: list[str]
    allow_customer_data: bool
    allow_cloud_code: bool
    allowed_agents: list[Literal['codex', 'claude']]
    retention_days: int
    daily_invocation_limit: int


class AIPolicyOutput(DefaultAIPolicyOutput):
    id: str
    created_at: datetime
    updated_at: datetime


class ReconciliationOutput(Output):
    outcome: Literal['completed', 'not_executed'] | None = None
    provider_reference: str | None = None
    actor_id: str | None = None
    at: datetime | None = None


class ModelInvocationOutput(Output):
    id: str
    revision: int
    project_id: str
    actor_id: str
    provider: str
    model: str
    purpose: str
    prompt_version: str
    state: str
    usage: dict[str, int]
    reconciliation: ReconciliationOutput
    created_at: datetime
    completed_at: datetime | None

from typing import Literal

from fde.core.responses import Output

ThinkingEffort = Literal["low", "medium", "high", "xhigh", "max"]
PersonaScope = Literal["builtin", "private", "project", "team"]


class PersonaSummaryOutput(Output):
    id: str
    revision: int
    scope: PersonaScope
    owner_id: str | None
    project_id: str | None
    name: str
    description: str
    recommended_thinking_effort: ThinkingEffort | None
    archived: bool


class PersonaDetailOutput(PersonaSummaryOutput):
    core_charter: str
    workflow_rules: list[str]
    playbook_markdown: str

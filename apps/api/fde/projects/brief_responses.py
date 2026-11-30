from datetime import datetime
from typing import Annotated, Literal

from pydantic import Field, model_validator

from fde.core.responses import EntityOutput, Output

# Character bounds are deterministic across languages; they are not token estimates.
BRIEF_MAX_CHARACTERS = 2400
BriefLine = Annotated[str, Field(min_length=1, max_length=300)]


class BriefGlossaryEntry(Output):
    term: str = Field(min_length=1, max_length=80)
    meaning: str = Field(min_length=1, max_length=200)


class BriefContent(Output):
    goal: str = Field(default="", max_length=600)
    constraints: list[BriefLine] = Field(default_factory=list, max_length=10)
    decisions: list[BriefLine] = Field(default_factory=list, max_length=10)
    glossary: list[BriefGlossaryEntry] = Field(default_factory=list, max_length=10)
    blockers: list[BriefLine] = Field(default_factory=list, max_length=8)
    next_actions: list[BriefLine] = Field(default_factory=list, max_length=8)

    @model_validator(mode="after")
    def compact_content(self):
        length = len(self.goal) + sum(len(line) for lines in (
            self.constraints, self.decisions, self.blockers, self.next_actions) for line in lines)
        length += sum(len(item.term) + len(item.meaning) for item in self.glossary)
        if length > BRIEF_MAX_CHARACTERS:
            raise ValueError(f"Brief text is limited to {BRIEF_MAX_CHARACTERS} characters in total")
        return self


class ProjectLivingBriefOutput(BriefContent):
    project_id: str
    revision: int
    updated_by: str | None
    updated_at: datetime | None
    accepted_proposal_id: str | None


class ProjectBriefProposalOutput(EntityOutput):
    project_id: str
    base_revision: int
    content: BriefContent
    rationale: str
    source: Literal["human", "ai", "device"]
    proposed_by: str
    source_device_id: str | None
    state: Literal["pending", "accepted", "rejected"]
    decided_by: str | None
    decided_at: datetime | None
    applied_revision: int | None

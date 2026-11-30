"""Public response DTOs; fields mirror the domain's authorized wire projection."""
from datetime import datetime
from typing import Literal

from fde.core.responses import (
    Output,
    Page,
)


class ConversationOutput(Output):
    id: str
    revision: int
    project_id: str
    kind: str
    title: str
    history_mode: str
    created_at: datetime


class ConversationMembershipOutput(Output):
    id: str
    revision: int
    principal_id: str
    active: bool
    joined_at: datetime
    history_since: datetime
    last_read_id: str | None


class ObjectReferenceOutput(Output):
    kind: Literal['asset_version', 'media', 'requirement_version', 'task', 'release', 'execution']
    object_id: str
    start_ms: int | None = None
    end_ms: int | None = None
    transcript_version_id: str | None = None
    session_id: str | None = None
    track_id: str | None = None
    page: int | None = None
    cell: str | None = None

class RestrictedReferenceOutput(Output):
    restricted: Literal[True]

class ConversationParticipantOutput(Output):
    principal_id: str
    joined_at: datetime

class ConversationDetailOutput(ConversationOutput):
    membership: ConversationMembershipOutput
    members: list[ConversationParticipantOutput]

class ConversationMembershipChangeOutput(Output):
    conversation_revision: int
    member: ConversationMembershipOutput

class ConversationLeaveOutput(Output):
    id: str
    revision: int
    left: Literal[True]



class MessageOutput(Output):
    id: str
    revision: int
    project_id: str
    conversation_id: str
    author_id: str
    body: str
    references: list[ObjectReferenceOutput | RestrictedReferenceOutput]
    edited_at: datetime | None
    deleted_at: datetime | None
    created_at: datetime


    deleted: bool

class MessagePageOutput(Page[MessageOutput]):
    last_read_id: str | None

# Named customer outputs remain independent contracts even where selected fields coincide.
class PortalConversationOutput(ConversationOutput):
    pass

class PortalConversationDetailOutput(ConversationDetailOutput):
    pass

class PortalMessageOutput(MessageOutput):
    pass

class PortalMessagePageOutput(Page[PortalMessageOutput]):
    last_read_id: str | None


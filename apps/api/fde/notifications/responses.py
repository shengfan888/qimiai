from datetime import datetime
from typing import Literal

from pydantic import Field

from fde.core.responses import Audience, JsonObject, Output

NoticeCode = Literal['submission_received', 'progress_published', 'requirement_published', 'requirement_confirmed', 'release_published', 'release_decided', 'material_requested', 'message_received']
EmailDeliveryStatus = Literal['disabled', 'not_configured', 'ready', 'opted_out']


class EventEnvelopeOutput(Output):
    event_id: str
    type: str
    schema_version: Literal[1]
    actor: str
    project: str | None
    object_id: str
    object_version: int = Field(ge=1)
    audience: Audience
    policy_revision: int = Field(ge=0)
    occurred_at: datetime
    position: int = Field(ge=1)
    correlation_id: str | None
    idempotency_key: str | None
    payload: JsonObject
    owner_id: str | None
    participants: list[str]


class EventFeedOutput(Output):
    items: list[EventEnvelopeOutput]
    cursor: int


class EventBaselineOutput(Output):
    cursor: int
    projects: list[str]


class NotificationTargetOutput(Output):
    type: Literal['submission', 'project', 'requirement', 'release', 'material_request', 'message']
    id: str


class NotificationOutput(Output):
    id: str
    revision: int
    code: NoticeCode
    text: str
    project_id: str
    target: NotificationTargetOutput
    occurred_at: datetime
    read_at: datetime | None
    requires_action: bool
    resolved_at: datetime | None


class NoticeCountOutput(Output):
    code: NoticeCode
    text: str
    unread_count: int
    open_todo_count: int


class NotificationSummaryOutput(Output):
    unread_count: int
    open_todo_count: int
    groups: list[NoticeCountOutput]
    email_delivery: EmailDeliveryStatus


class EmailPreferenceOutput(Output):
    enabled: bool
    revision: int
    consented_at: datetime | None
    frequency: Literal['daily']
    timezone: Literal['UTC']
    delivery_status: EmailDeliveryStatus

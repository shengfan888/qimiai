from typing import Annotated, Literal

from fastapi import Depends, Query
from pydantic import Field, model_validator

from fde.conversations import service
from fde.conversations.responses import (
    ConversationDetailOutput,
    ConversationLeaveOutput,
    ConversationMembershipChangeOutput,
    ConversationMembershipOutput,
    ConversationOutput,
    MessageOutput,
    MessagePageOutput,
    PortalConversationDetailOutput,
    PortalConversationOutput,
    PortalMessageOutput,
    PortalMessagePageOutput,
)
from fde.core.api import Context, Router, Schema, get_context, permission
from fde.core.responses import Page

router = Router(tags=["conversations"])
Ctx = Annotated[Context, Depends(get_context)]


class ConversationCreate(Schema):
    kind: Literal[
        "project_group", "temporary_group", "private", "customer_group", "customer_private"
    ]
    title: str = Field(min_length=1, max_length=200)
    principal_ids: list[str] = Field(default_factory=list, max_length=100)
    history_mode: Literal["since_join", "all"] = "since_join"


class CustomerPrivateCreate(Schema):
    contact_id: str


class MemberSet(Schema):
    active: bool


class ObjectReference(Schema):
    kind: Literal["asset_version", "media", "requirement_version", "task", "release", "execution"]
    object_id: str
    start_ms: int | None = Field(default=None, ge=0)
    end_ms: int | None = Field(default=None, ge=0)
    transcript_version_id: str | None = None
    session_id: str | None = None
    track_id: str | None = None
    page: int | None = Field(default=None, ge=1)
    cell: str | None = Field(default=None, max_length=40)

    @model_validator(mode="after")
    def valid_anchor(self):
        if self.kind == "media":
            if self.start_ms is None or self.end_ms is None or self.end_ms <= self.start_ms:
                raise ValueError("Media references require a positive fixed time span")
            if bool(self.session_id) != bool(self.track_id):
                raise ValueError("Capture anchors require both session_id and track_id")
        elif any(
            value is not None
            for value in (
                self.start_ms,
                self.end_ms,
                self.transcript_version_id,
                self.session_id,
                self.track_id,
            )
        ):
            raise ValueError("Media positions only apply to media references")
        if self.kind not in {"asset_version", "media"} and (
            self.page is not None or self.cell is not None
        ):
            raise ValueError("Page and cell anchors only apply to fixed asset versions")
        return self


class MessageEdit(Schema):
    body: str = Field(default="", max_length=20000)
    references: list[ObjectReference] = Field(default_factory=list, max_length=20)

    @model_validator(mode="after")
    def nonempty(self):
        if not self.body.strip() and not self.references:
            raise ValueError("Messages need text or a validated object reference")
        return self


class MessageCreate(MessageEdit):
    client_message_id: str = Field(min_length=1, max_length=100)


class ReadMark(Schema):
    message_id: str


@router.post(
    "/v1/projects/{project_id}/conversations", response_model=ConversationOutput, response_model_exclude_unset=True,
    openapi_extra=permission("project.read", "conversation"),
)
def create_conversation(project_id: str, body: ConversationCreate, ctx: Ctx):
    return service.create_conversation(ctx, project_id, body)


@router.get(
    "/v1/projects/{project_id}/conversations", response_model=Page[ConversationOutput], response_model_exclude_unset=True,
    openapi_extra=permission("private.read", "conversation"),
)
def conversations(
    project_id: str, ctx: Ctx, after: str | None = None, limit: int = Query(50, ge=1, le=100)
):
    return service.list_conversations(ctx, project_id, after, limit)


@router.get(
    "/v1/conversations/{conversation_id}", response_model=ConversationDetailOutput, response_model_exclude_unset=True, openapi_extra=permission("private.read", "conversation")
)
def conversation(conversation_id: str, ctx: Ctx):
    return service.get_conversation(ctx, conversation_id)


@router.put(
    "/v1/conversations/{conversation_id}/members/{principal_id}", response_model=ConversationMembershipChangeOutput, response_model_exclude_unset=True,
    openapi_extra=permission("private.edit", "conversation"),
)
def set_member(conversation_id: str, principal_id: str, body: MemberSet, ctx: Ctx):
    return service.set_member(ctx, conversation_id, principal_id, body.active)


@router.post(
    "/v1/conversations/{conversation_id}/messages", response_model=MessageOutput, response_model_exclude_unset=True,
    openapi_extra=permission("private.edit", "message"),
)
def send_message(conversation_id: str, body: MessageCreate, ctx: Ctx):
    return service.send_message(ctx, conversation_id, body)


@router.get(
    "/v1/conversations/{conversation_id}/messages", response_model=MessagePageOutput, response_model_exclude_unset=True,
    openapi_extra=permission("private.read", "message"),
)
def messages(
    conversation_id: str, ctx: Ctx, after: str | None = None, limit: int = Query(50, ge=1, le=100)
):
    return service.list_messages(ctx, conversation_id, after, limit)


@router.get("/v1/messages/{message_id}", response_model=MessageOutput, response_model_exclude_unset=True, openapi_extra=permission("private.read", "message"))
def message(message_id: str, ctx: Ctx):
    return service.get_message(ctx, message_id)


@router.patch("/v1/messages/{message_id}", response_model=MessageOutput, response_model_exclude_unset=True, openapi_extra=permission("private.edit", "message"))
def revise(message_id: str, body: MessageEdit, ctx: Ctx):
    return service.revise_message(ctx, message_id, body)


@router.delete("/v1/messages/{message_id}", response_model=MessageOutput, response_model_exclude_unset=True, openapi_extra=permission("private.edit", "message"))
def delete(message_id: str, ctx: Ctx):
    return service.revise_message(ctx, message_id, delete=True)


@router.post(
    "/v1/conversations/{conversation_id}/read", response_model=ConversationMembershipOutput, response_model_exclude_unset=True,
    openapi_extra=permission("private.edit", "conversation_member"),
)
def read(conversation_id: str, body: ReadMark, ctx: Ctx):
    return service.mark_read(ctx, conversation_id, body.message_id)


@router.post(
    "/v1/portal/projects/{project_id}/conversations/private", response_model=PortalConversationOutput, response_model_exclude_unset=True,
    openapi_extra=permission("portal.submit", "portal_conversation"),
)
def customer_private(project_id: str, body: CustomerPrivateCreate, ctx: Ctx):
    return service.create_customer_private(ctx, project_id, body.contact_id)


@router.get(
    "/v1/portal/projects/{project_id}/conversations", response_model=Page[PortalConversationOutput], response_model_exclude_unset=True,
    openapi_extra=permission("portal.read", "portal_conversation"),
)
def portal_conversations(
    project_id: str, ctx: Ctx, after: str | None = None, limit: int = Query(50, ge=1, le=100)
):
    return service.portal_conversations(ctx, project_id, after, limit)


@router.get(
    "/v1/portal/conversations/{conversation_id}", response_model=PortalConversationDetailOutput, response_model_exclude_unset=True,
    openapi_extra=permission("private.read", "portal_conversation"),
)
def portal_conversation(conversation_id: str, ctx: Ctx):
    return service.portal_conversation(ctx, conversation_id)


@router.post(
    "/v1/portal/conversations/{conversation_id}/leave", response_model=ConversationLeaveOutput, response_model_exclude_unset=True,
    openapi_extra=permission("private.edit", "portal_conversation"),
)
def portal_leave(conversation_id: str, ctx: Ctx):
    return service.portal_leave(ctx, conversation_id)


@router.post(
    "/v1/portal/conversations/{conversation_id}/messages", response_model=PortalMessageOutput, response_model_exclude_unset=True,
    openapi_extra=permission("private.edit", "portal_message"),
)
def portal_send_message(conversation_id: str, body: MessageCreate, ctx: Ctx):
    return service.send_message(ctx, conversation_id, body, portal=True)


@router.get(
    "/v1/portal/conversations/{conversation_id}/messages", response_model=PortalMessagePageOutput, response_model_exclude_unset=True,
    openapi_extra=permission("private.read", "portal_message"),
)
def portal_messages(
    conversation_id: str, ctx: Ctx, after: str | None = None, limit: int = Query(50, ge=1, le=100)
):
    return service.portal_messages(ctx, conversation_id, after, limit)


@router.get(
    "/v1/portal/messages/{message_id}", response_model=PortalMessageOutput, response_model_exclude_unset=True, openapi_extra=permission("private.read", "portal_message")
)
def portal_message(message_id: str, ctx: Ctx):
    return service.portal_message(ctx, message_id)


@router.patch(
    "/v1/portal/messages/{message_id}", response_model=PortalMessageOutput, response_model_exclude_unset=True, openapi_extra=permission("private.edit", "portal_message")
)
def portal_revise(message_id: str, body: MessageEdit, ctx: Ctx):
    return service.revise_message(ctx, message_id, body, portal=True)


@router.delete(
    "/v1/portal/messages/{message_id}", response_model=PortalMessageOutput, response_model_exclude_unset=True, openapi_extra=permission("private.edit", "portal_message")
)
def portal_delete(message_id: str, ctx: Ctx):
    return service.revise_message(ctx, message_id, portal=True, delete=True)


@router.post(
    "/v1/portal/conversations/{conversation_id}/read", response_model=ConversationMembershipOutput, response_model_exclude_unset=True,
    openapi_extra=permission("private.edit", "portal_conversation_member"),
)
def portal_read(conversation_id: str, body: ReadMark, ctx: Ctx):
    return service.mark_read(ctx, conversation_id, body.message_id, portal=True)

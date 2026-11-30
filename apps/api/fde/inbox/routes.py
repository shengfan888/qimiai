from datetime import datetime
from typing import Literal

from fastapi import Depends, Query
from pydantic import Field

from fde.core.api import Context, Router, Schema, get_context, permission
from fde.core.responses import Page
from fde.inbox import service
from fde.inbox.inputs import ItemEdit
from fde.inbox.responses import CandidateChangeOutput, InboxItemDetailOutput, InboxItemOutput

router = Router(tags=["inbox"])


class ItemCreate(Schema):
    title: str = Field(min_length=1, max_length=255)
    source_kind: Literal["manual_upload", "manual_chat", "capture", "external_import"]
    source_reference: str | None = Field(default=None, max_length=2048)
    source_time: datetime | None = None
    completeness: Literal["complete", "partial", "unknown"] = "unknown"
    asset_version_id: str | None = None
    capture_session_id: str | None = None
    metadata: dict = Field(default_factory=dict)


class CandidateCreate(Schema):
    project_id: str
    classification: Literal["relevant", "cross_project", "uncertain", "excluded"]
    reason: str = Field(default="", max_length=2000)


class ItemAssignment(Schema):
    project_id: str | None = Field(min_length=1, max_length=36)


@router.post("/v1/inbox", response_model=InboxItemOutput, response_model_exclude_unset=True, openapi_extra=permission("private.edit", "inbox_item"))
def create(data: ItemCreate, ctx: Context = Depends(get_context)):
    return service.create(ctx, data)


@router.get("/v1/inbox", response_model=Page[InboxItemOutput], response_model_exclude_unset=True, openapi_extra=permission("private.read", "inbox_item"))
def items(limit: int = Query(50, ge=1, le=100), after: str | None = None,
          order: Literal["oldest", "recent"] = "oldest",
          ctx: Context = Depends(get_context)):
    return service.list_items(ctx.db, ctx.actor, limit=limit, after=after, order=order)


@router.get("/v1/inbox/{item_id}", response_model=InboxItemDetailOutput, response_model_exclude_unset=True, openapi_extra=permission("private.read", "inbox_item"))
def item(item_id: str, ctx: Context = Depends(get_context)):
    row = service.get_item(ctx.db, ctx.actor, item_id)
    return service.detail(ctx.db, row)


@router.patch("/v1/inbox/{item_id}", response_model=InboxItemDetailOutput, response_model_exclude_unset=True, openapi_extra=permission("private.edit", "inbox_item"))
def edit(item_id: str, data: ItemEdit, ctx: Context = Depends(get_context)):
    return service.edit(ctx, item_id, data)


@router.post("/v1/inbox/{item_id}/assign", response_model=InboxItemDetailOutput, response_model_exclude_unset=True, openapi_extra=permission("private.edit", "inbox_item"))
def assign(item_id: str, data: ItemAssignment, ctx: Context = Depends(get_context)):
    return service.assign(ctx, item_id, data.project_id)


@router.post("/v1/inbox/{item_id}/candidates", response_model=CandidateChangeOutput, response_model_exclude_unset=True, openapi_extra=permission("private.edit", "inbox_item"))
def candidate(item_id: str, data: CandidateCreate, ctx: Context = Depends(get_context)):
    return service.set_candidate(ctx, item_id, data)


@router.post("/v1/inbox/{item_id}/candidates/{candidate_id}/confirm", response_model=CandidateChangeOutput, response_model_exclude_unset=True, openapi_extra=permission("private.edit", "inbox_item"))
def confirm(item_id: str, candidate_id: str, ctx: Context = Depends(get_context)):
    return service.confirm_candidate(ctx, item_id, candidate_id)

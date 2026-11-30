from typing import Literal

from fastapi import Depends, Query
from pydantic import Field

from fde.assets.responses import AssetOutput
from fde.core.api import Context, Router, Schema, get_context, permission
from fde.core.responses import Page
from fde.sync import service
from fde.sync.responses import (
    SyncBaselineOutput,
    SyncChangesOutput,
    SyncOperationOutput,
    SyncRootOutput,
)

router = Router(tags=["sync"])


class RootCreate(Schema):
    project_id: str
    root_fingerprint: str = Field(min_length=16, max_length=128)
    writer_id: str = Field(min_length=1, max_length=128)
    exclusions: list[str] = Field(default_factory=list, max_length=100)


class BaselineAck(Schema):
    snapshot_id: str
    baseline_token: str


class CursorAck(Schema):
    baseline_token: str
    cursor: int = Field(ge=0, le=9223372036854775807)


class OperationCreate(Schema):
    operation_key: str = Field(min_length=1, max_length=100)
    asset_id: str | None = None
    kind: Literal["upload", "download", "rename", "delete"]
    detail: dict = Field(default_factory=dict)
    baseline_token: str
    cursor: int = Field(ge=0)


@router.post("/v1/sync/roots", response_model=SyncRootOutput, response_model_exclude_unset=True, openapi_extra=permission("project.edit", "sync_root"))
def register(data: RootCreate, ctx: Context = Depends(get_context)):
    return service.register(ctx, data)


@router.get("/v1/sync/roots/{root_id}", response_model=SyncRootOutput, response_model_exclude_unset=True, openapi_extra=permission("project.edit", "sync_root"))
def root(root_id: str, ctx: Context = Depends(get_context)):
    return service.root_dict(service.get_root(ctx.db, ctx.actor, root_id))


@router.post("/v1/sync/roots/{root_id}/baseline", response_model=SyncBaselineOutput, response_model_exclude_unset=True, openapi_extra=permission("project.edit", "sync_root"))
def baseline(root_id: str, ctx: Context = Depends(get_context)):
    return service.baseline(ctx, root_id)


@router.get("/v1/sync/roots/{root_id}/baselines/{snapshot_id}", response_model=Page[AssetOutput], response_model_exclude_unset=True, openapi_extra=permission("project.edit", "sync_root"))
def baseline_page(root_id: str, snapshot_id: str, after: str | None = None,
                  limit: int = Query(100, ge=1, le=100), ctx: Context = Depends(get_context)):
    return service.baseline_page(ctx.db, ctx.actor, root_id, snapshot_id, after, limit)


@router.post("/v1/sync/roots/{root_id}/acknowledge", response_model=SyncRootOutput, response_model_exclude_unset=True, openapi_extra=permission("project.edit", "sync_root"))
def acknowledge(root_id: str, data: BaselineAck, ctx: Context = Depends(get_context)):
    return service.acknowledge(ctx, root_id, data)


@router.post("/v1/sync/roots/{root_id}/cursor", response_model=SyncRootOutput, response_model_exclude_unset=True, openapi_extra=permission("project.edit", "sync_root"))
def advance_cursor(root_id: str, data: CursorAck, ctx: Context = Depends(get_context)):
    return service.advance_cursor(ctx, root_id, data)


@router.get("/v1/projects/{project_id}/sync/changes", response_model=SyncChangesOutput, response_model_exclude_unset=True, openapi_extra=permission("project.read", "sync_change"))
def changes(project_id: str, cursor: int = Query(0, ge=0), limit: int = Query(100, ge=1, le=100),
            ctx: Context = Depends(get_context)):
    return service.changes(ctx.db, ctx.actor, project_id, cursor, limit)


@router.post("/v1/sync/roots/{root_id}/operations", response_model=SyncOperationOutput, response_model_exclude_unset=True, openapi_extra=permission("project.edit", "sync_operation"))
def operation(root_id: str, data: OperationCreate, ctx: Context = Depends(get_context)):
    return service.operation(ctx, root_id, data)

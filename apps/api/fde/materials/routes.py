from types import SimpleNamespace
from typing import Literal
from uuid import UUID

from fastapi import Depends, Query
from pydantic import AwareDatetime, Field, HttpUrl, model_validator

from fde.assets import service as assets
from fde.core.api import Context, Router, Schema, get_context, permission
from fde.core.errors import Problem
from fde.core.responses import Items, Page
from fde.inbox import service as inbox
from fde.inbox.inputs import ItemEdit
from fde.materials import service
from fde.materials.responses import (
    MaterialDetailOutput,
    MaterialEvidenceOutput,
    MaterialKind,
    MaterialOutput,
)

router = Router(tags=["materials"])


class MaterialCreate(Schema):
    title: str = Field(min_length=1, max_length=255)
    kind: MaterialKind
    text: str = Field(default="", max_length=100_000)
    asset_version_id: UUID | None = None
    capture_session_id: UUID | None = None
    source_reference: HttpUrl | None = None
    source_time: AwareDatetime | None = None
    collection_group_id: UUID | None = None

    @model_validator(mode="after")
    def source_required(self):
        if self.kind in {"file", "audio", "video"} and not self.asset_version_id:
            raise ValueError("File materials need an uploaded asset version")
        if (self.kind == "capture") != bool(self.capture_session_id):
            raise ValueError("Capture materials need a native capture session")
        if self.kind == "link" and not self.source_reference:
            raise ValueError("Link materials need an HTTP(S) reference")
        return self


class MaterialAssignment(Schema):
    project_id: UUID | None


class MaterialSelection(Schema):
    material_id: str = Field(max_length=50)
    revision: int = Field(ge=1)


class MaterialBatchAssignment(MaterialAssignment):
    items: list[MaterialSelection] = Field(min_length=1, max_length=100)


class MaterialShare(Schema):
    project_id: UUID
    asset_version_id: UUID
    visibility: Literal["team"]


@router.get("/v1/materials", response_model=Page[MaterialOutput],
            openapi_extra=permission("private.read", "material"))
def materials(project_id: UUID | None = None, kind: MaterialKind | None = None,
              q: str | None = Query(default=None, max_length=200), unassigned: bool = False,
              after: str | None = Query(default=None, max_length=50), limit: int = Query(50, ge=1, le=100),
              ctx: Context = Depends(get_context)):
    return service.list_materials(ctx, project_id=str(project_id) if project_id else None,
        kind=kind, query=q, unassigned=unassigned, after=after, limit=limit)


@router.post("/v1/materials", response_model=MaterialDetailOutput,
             openapi_extra=permission("private.edit", "material"))
def create(data: MaterialCreate, ctx: Context = Depends(get_context)):
    metadata = {"material_kind": data.kind, "note": data.text}
    if data.collection_group_id:
        metadata["collection_group_id"] = str(data.collection_group_id)
    kind = "capture" if data.capture_session_id else "manual_upload" if data.asset_version_id else "manual_chat"
    item = inbox.create(ctx, SimpleNamespace(title=data.title, source_kind=kind,
        source_reference=str(data.source_reference) if data.source_reference else None,
        source_time=data.source_time, completeness="unknown" if data.capture_session_id else "complete",
        asset_version_id=str(data.asset_version_id) if data.asset_version_id else None,
        capture_session_id=str(data.capture_session_id) if data.capture_session_id else None, metadata=metadata))
    return service.get_material(ctx, f"inbox:{item['id']}", detail=True)


@router.post("/v1/materials/assign", response_model=Items[MaterialOutput],
             openapi_extra=permission("private.edit", "material"))
def batch_assign(data: MaterialBatchAssignment, ctx: Context = Depends(get_context)):
    if len({item.material_id for item in data.items}) != len(data.items):
        raise Problem(422, "duplicate_material", "批量归属不能重复选择同一资料")
    for item in sorted(data.items, key=lambda item: item.material_id):
        source, identifier = service.source_id(item.material_id)
        if source != "inbox":
            raise Problem(409, "material_import_required", "先将私人原件加入资料收件箱，再批量归属")
        inbox.assign(ctx, identifier, str(data.project_id) if data.project_id else None,
                     expected_revision=item.revision)
    return {"items": [service.get_material(ctx, item.material_id) for item in data.items]}


@router.get("/v1/materials/{material_id}", response_model=MaterialDetailOutput,
            openapi_extra=permission("private.read", "material"))
def material(material_id: str, ctx: Context = Depends(get_context)):
    return service.get_material(ctx, material_id, detail=True)


@router.patch("/v1/materials/{material_id}", response_model=MaterialDetailOutput,
              openapi_extra=permission("private.edit", "material"))
def edit(material_id: str, data: ItemEdit, ctx: Context = Depends(get_context)):
    source, identifier = service.source_id(material_id)
    if source != "inbox":
        raise Problem(409, "material_immutable_source", "原文件按版本保留；编辑文稿或上传新版本")
    inbox.edit(ctx, identifier, data)
    return service.get_material(ctx, material_id, detail=True)


@router.post("/v1/materials/{material_id}/assign", response_model=MaterialDetailOutput,
             openapi_extra=permission("private.edit", "material"))
def assign(material_id: str, data: MaterialAssignment, ctx: Context = Depends(get_context)):
    source, identifier = service.source_id(material_id)
    if source != "inbox":
        raise Problem(409, "material_import_required", "先将私人原件加入资料收件箱，再更改归属")
    inbox.assign(ctx, identifier, str(data.project_id) if data.project_id else None)
    return service.get_material(ctx, material_id, detail=True)


@router.post("/v1/materials/{material_id}/share", response_model=MaterialDetailOutput,
             openapi_extra=permission("private.edit", "material"))
def share(material_id: str, data: MaterialShare, ctx: Context = Depends(get_context)):
    material = service.get_material(ctx, material_id)
    if material["asset_version_id"] != str(data.asset_version_id):
        raise Problem(409, "material_source_changed", "选择的原件版本与当前资料不符")
    identifier = assets.share_private_version(ctx, str(data.asset_version_id), str(data.project_id))
    return service.get_material(ctx, f"asset:{identifier}", detail=True)


@router.get("/v1/materials/{material_id}/evidence", response_model=MaterialEvidenceOutput,
            openapi_extra=permission("private.read", "material"))
def evidence(material_id: str, offset: int = Query(0, ge=0), limit: int = Query(100, ge=1, le=200),
             result_id: UUID | None = None, ctx: Context = Depends(get_context)):
    from fde.ingestion.service import selected_evidence

    material = service.get_material(ctx, material_id)
    version_id = material["asset_version_id"]
    if not version_id:
        raise Problem(409, "material_original_required", "这份资料暂时没有可定位的原件版本")
    selected = selected_evidence(ctx.db, ctx.actor, version_id)
    if offset and not result_id:
        raise Problem(422, "evidence_revision_required", "继续读取时请带上首屏的 result_id")
    if result_id and str(result_id) != selected["result_id"]:
        raise Problem(409, "evidence_changed", "采用的转写或解析结果已变化，请重新读取")
    spans = selected["spans"]
    return {"material_id": material_id, "asset_version_id": version_id,
        "result_id": selected["result_id"], "spans": spans[offset:offset + limit],
        "next_offset": offset + limit if len(spans) > offset + limit else None}

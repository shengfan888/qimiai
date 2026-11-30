import re
from datetime import datetime
from typing import Literal
from urllib.parse import quote

from fastapi import Depends, Query, Request
from fastapi.responses import StreamingResponse
from pydantic import Field
from sqlalchemy import or_, select

from fde.assets import service
from fde.assets.models import Asset, AssetVersion
from fde.assets.responses import (
    AssetOutput,
    AssetVersionOutput,
    SignedPartOutput,
    UploadCompleteOutput,
    UploadOutput,
)
from fde.assets.storage import get_store
from fde.core.api import Context, Router, Schema, get_context, permission
from fde.core.db import utcnow
from fde.core.errors import Problem
from fde.core.openapi import DOWNLOAD_RESPONSES
from fde.core.responses import Page

router = Router(tags=["assets"])


class UploadCreate(Schema):
    project_id: str | None = None
    asset_id: str | None = None
    filename: str = Field(min_length=1, max_length=255)
    path: str | None = Field(default=None, max_length=1024)
    size: int = Field(gt=0, le=10 * 1024**3)
    media_type: str = Field(default="application/octet-stream", max_length=255, pattern=r"^[\w.+-]+/[\w.+-]+$")
    audience: Literal["internal", "private"] = "private"
    base_version_id: str | None = None


class Part(Schema):
    number: int = Field(ge=1, le=10000)
    etag: str = Field(min_length=1, max_length=200)


class UploadComplete(Schema):
    sha256: str = Field(pattern=r"^[a-fA-F0-9]{64}$")
    parts: list[Part] = Field(min_length=1, max_length=10000)


class VersionCommit(Schema):
    base_version_id: str | None = None
    manifest: dict = Field(default_factory=dict)
    sync_root_id: str | None = None
    baseline_token: str | None = None
    sync_cursor: int | None = Field(default=None, ge=0)


class Restore(Schema):
    version_id: str


class Rename(Schema):
    path: str = Field(min_length=1, max_length=1024)


class RetentionPolicy(Schema):
    expires_at: datetime | None = None
    retain_until: datetime | None = None
    reason: str = Field(min_length=1, max_length=1000)


def public_version(value):
    return {key: item for key, item in value.items() if key not in {"storage_key", "participants"}}


@router.post("/v1/uploads", response_model=UploadOutput, response_model_exclude_unset=True, openapi_extra=permission("private.edit", "upload"))
def create_upload(data: UploadCreate, ctx: Context = Depends(get_context)):
    return service.create_upload(ctx, data)


@router.post("/v1/portal/uploads", response_model=UploadOutput, response_model_exclude_unset=True, openapi_extra=permission("portal.submit", "upload"))
def portal_create_upload(data: UploadCreate, ctx: Context = Depends(get_context)):
    return service.create_upload(ctx, data, portal=True)


@router.get("/v1/uploads/{upload_id}", response_model=UploadOutput, response_model_exclude_unset=True, openapi_extra=permission("private.read", "upload"))
@router.get("/v1/portal/uploads/{upload_id}", response_model=UploadOutput, response_model_exclude_unset=True, openapi_extra=permission("portal.submit", "upload"))
def read_upload(upload_id: str, ctx: Context = Depends(get_context)):
    return service.upload_dict(service.get_upload(ctx.db, ctx.actor, upload_id))


@router.post("/v1/uploads/{upload_id}/parts/{part_number}", response_model=SignedPartOutput, response_model_exclude_unset=True, openapi_extra=permission("private.edit", "upload"))
@router.post("/v1/portal/uploads/{upload_id}/parts/{part_number}", response_model=SignedPartOutput, response_model_exclude_unset=True, openapi_extra=permission("portal.submit", "upload"))
def sign_part(upload_id: str, part_number: int, ctx: Context = Depends(get_context)):
    row = service.get_upload(ctx.db, ctx.actor, upload_id)
    if row.status != "uploading":
        raise Problem(409, "upload_state", "This upload is no longer accepting parts.")
    if not 1 <= part_number <= (row.expected_size + service.PART_SIZE - 1) // service.PART_SIZE:
        raise Problem(422, "invalid_part_number", "Part number exceeds the declared upload size.")
    size = min(service.PART_SIZE, row.expected_size - (part_number - 1) * service.PART_SIZE)
    return {"url": get_store().sign_part(row.object_key, row.multipart_id, part_number, size),
            "method": "PUT", "expires_in": 300, "part_number": part_number,
            "size": size, "headers": {"Content-Length": str(size)}}


@router.post("/v1/uploads/{upload_id}/complete", response_model=UploadCompleteOutput, response_model_exclude_unset=True, openapi_extra=permission("private.edit", "upload"))
@router.post("/v1/portal/uploads/{upload_id}/complete", response_model=UploadCompleteOutput, response_model_exclude_unset=True, openapi_extra=permission("portal.submit", "upload"))
def complete(upload_id: str, data: UploadComplete, ctx: Context = Depends(get_context)):
    return service.complete_upload(ctx, upload_id, data)


@router.post("/v1/uploads/{upload_id}/commit", response_model=AssetVersionOutput, response_model_exclude_unset=True, openapi_extra=permission("project.edit", "asset"))
@router.post("/v1/portal/uploads/{upload_id}/commit", response_model=AssetVersionOutput, response_model_exclude_unset=True, openapi_extra=permission("portal.submit", "asset"))
def commit(upload_id: str, data: VersionCommit, ctx: Context = Depends(get_context)):
    return public_version(service.commit_upload(ctx, upload_id, data))


@router.get("/v1/projects/{project_id}/assets", response_model=Page[AssetOutput], response_model_exclude_unset=True, openapi_extra=permission("project.read", "asset"))
def list_assets(project_id: str, limit: int = Query(50, ge=1, le=100),
                after: str | None = None, ctx: Context = Depends(get_context)):
    ctx.require("project.read", project_id)
    stmt = select(Asset).where(Asset.project_id == project_id, Asset.audience == "internal", Asset.status == "active")
    stmt = stmt.where(or_(Asset.expires_at.is_(None), Asset.expires_at > utcnow()))
    if after:
        stmt = stmt.where(Asset.id > after)
    rows = ctx.db.scalars(stmt.order_by(Asset.id).limit(limit + 1)).all()
    return {"items": [service.asset_dict(row) for row in rows[:limit]],
            "next_cursor": rows[limit - 1].id if len(rows) > limit else None}


@router.get("/v1/assets/{asset_id}", response_model=AssetOutput, response_model_exclude_unset=True, openapi_extra=permission("project.read", "asset"))
def asset(asset_id: str, ctx: Context = Depends(get_context)):
    return service.get_asset(ctx.db, ctx.actor, asset_id)


@router.patch("/v1/assets/{asset_id}", response_model=AssetOutput, response_model_exclude_unset=True, openapi_extra=permission("project.edit", "asset"))
def rename(asset_id: str, data: Rename, ctx: Context = Depends(get_context)):
    return service.rename_asset(ctx, asset_id, data.path)


@router.delete("/v1/assets/{asset_id}", response_model=AssetOutput, response_model_exclude_unset=True, openapi_extra=permission("project.edit", "asset"))
def delete(asset_id: str, ctx: Context = Depends(get_context)):
    return service.delete_asset(ctx, asset_id)


@router.put("/v1/assets/{asset_id}/retention", response_model=AssetOutput, response_model_exclude_unset=True, openapi_extra=permission("project.manage", "asset"))
def retention(asset_id: str, data: RetentionPolicy, ctx: Context = Depends(get_context)):
    return service.set_retention(ctx, asset_id, data)


@router.get("/v1/assets/{asset_id}/versions", response_model=Page[AssetVersionOutput], response_model_exclude_unset=True, openapi_extra=permission("project.read", "asset"))
def versions(asset_id: str, limit: int = Query(50, ge=1, le=100), after: str | None = None,
             ctx: Context = Depends(get_context)):
    service.get_asset(ctx.db, ctx.actor, asset_id)
    stmt = select(AssetVersion).where(AssetVersion.asset_id == asset_id, AssetVersion.deleted_at.is_(None))
    if after:
        stmt = stmt.where(AssetVersion.id > after)
    rows = ctx.db.scalars(stmt.order_by(AssetVersion.id).limit(limit + 1)).all()
    return {"items": [public_version(service.get_version(ctx.db, ctx.actor, row.id)) for row in rows[:limit]],
            "next_cursor": rows[limit - 1].id if len(rows) > limit else None}


@router.post("/v1/assets/{asset_id}/restore", response_model=AssetVersionOutput, response_model_exclude_unset=True, openapi_extra=permission("project.edit", "asset"))
def restore(asset_id: str, data: Restore, ctx: Context = Depends(get_context)):
    return public_version(service.restore_version(ctx, asset_id, data.version_id))


def _download(version, request, *, inline=False):
    size = version["size"]
    etag = '"' + version["sha256"] + '"'
    byte_range = None
    requested = request.headers.get("range")
    if requested and request.headers.get("if-range", etag) == etag:
        match = re.fullmatch(r"bytes=(\d*)-(\d*)", requested.strip()) if len(requested) <= 100 else None
        if match and any(match.groups()) and size > 0:
            first, last = match.groups()
            if first:
                start, end = int(first), min(int(last), size - 1) if last else size - 1
            else:
                start, end = max(size - int(last), 0), size - 1
            if start <= end and start < size:
                byte_range = (start, end)
        if byte_range is None:
            raise Problem(416, "range_not_satisfiable", "请求的单一字节范围无效或超出文件范围",
                          headers={"Content-Range": f"bytes */{size}", "Accept-Ranges": "bytes"})
    media_type = version["media_type"]
    safe_inline = inline and (media_type == "application/pdf" or media_type.startswith(("audio/", "video/"))
        or media_type in {"image/png", "image/jpeg", "image/gif", "image/webp", "image/avif"})
    headers = {"Content-Disposition": f"{'inline' if safe_inline else 'attachment'}; filename*=UTF-8''{quote(version['filename'], safe='')}",
               "Content-Length": str(byte_range[1] - byte_range[0] + 1 if byte_range else size),
               "Accept-Ranges": "bytes", "ETag": etag,
               "Cache-Control": "private, no-store", "X-Content-Type-Options": "nosniff"}
    if byte_range:
        headers["Content-Range"] = f"bytes {byte_range[0]}-{byte_range[1]}/{size}"
    return StreamingResponse(
        get_store().chunks(version["storage_key"], **({"byte_range": byte_range} if byte_range else {})),
        media_type=media_type if safe_inline else "application/octet-stream",
        status_code=206 if byte_range else 200, headers=headers,
    )


@router.get("/v1/assets/versions/{version_id}/download", response_model=None, response_class=StreamingResponse, responses=DOWNLOAD_RESPONSES, openapi_extra=permission("project.read", "asset_version"))
def download(version_id: str, request: Request, inline: bool = False, ctx: Context = Depends(get_context)):
    return _download(service.get_version(ctx.db, ctx.actor, version_id), request, inline=inline)


@router.get("/v1/portal/assets/versions/{version_id}/download", response_model=None, response_class=StreamingResponse, responses=DOWNLOAD_RESPONSES, openapi_extra=permission("portal.read", "asset_version"))
def portal_download(version_id: str, request: Request, inline: bool = False, ctx: Context = Depends(get_context)):
    return _download(service.portal_version(ctx.db, ctx.actor, version_id), request, inline=inline)

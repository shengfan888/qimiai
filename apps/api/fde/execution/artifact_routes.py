"""Private artifact references and editable handoff text, without model generation."""
from ipaddress import ip_address
from typing import Literal
from uuid import UUID

from fastapi import Depends, Query
from pydantic import Field, HttpUrl, field_validator, model_validator
from sqlalchemy import or_, select
from sqlalchemy.orm import defer

from fde.access.service import filter_projects
from fde.assets.service import get_version
from fde.core.api import Context, Router, Schema, get_context, permission, serialize
from fde.core.errors import Problem
from fde.core.responses import Page
from fde.execution.models import Artifact
from fde.execution.responses import ArtifactDetailOutput, ArtifactOutput, ArtifactSourceOutput
from fde.execution.session_service import get_session, lock_session, source_message, summary

router = Router(tags=["execution"])
ARTIFACT_FIELDS = list(ArtifactOutput.model_fields)


class ArtifactInput(Schema):
    session_id: UUID
    message_id: str = Field(min_length=1, max_length=200)
    project_id: UUID | None = None
    title: str = Field(min_length=1, max_length=300)
    kind: Literal["document", "code_diff", "preview", "text"]
    asset_version_id: UUID | None = None
    preview_url: HttpUrl | None = Field(default=None, max_length=2048)
    content: str | None = Field(default=None, max_length=100_000)

    @field_validator("preview_url")
    @classmethod
    def safe_preview(cls, value):
        if value is None:
            return value
        host = (value.host or "").lower().rstrip(".")
        if (value.scheme != "https" or value.username or value.password or "." not in host
                or host.endswith((".localhost", ".local", ".internal"))):
            raise ValueError("Preview links must be public HTTPS URLs without credentials")
        try:
            address = ip_address(host.strip("[]"))
        except ValueError:
            pass
        else:
            if not address.is_global:
                raise ValueError("Preview links must not point to a private network")
        return value

    @model_validator(mode="after")
    def has_content(self):
        if not (self.asset_version_id or self.preview_url or self.content):
            raise ValueError("Include an existing asset version, a preview link or text")
        if self.kind == "preview" and not self.preview_url:
            raise ValueError("Preview artifacts require a preview URL")
        return self


class ArtifactEditInput(Schema):
    title: str | None = Field(default=None, min_length=1, max_length=300)
    content: str | None = Field(default=None, max_length=100_000)

    @model_validator(mode="after")
    def has_changes(self):
        if not self.model_fields_set:
            raise ValueError("Include a title or content change")
        if "title" in self.model_fields_set and self.title is None:
            raise ValueError("Artifact title cannot be null")
        return self


def validate_source(ctx, row, *, edit=False):
    if row.owner_id != ctx.actor.id:
        raise Problem(404, "artifact_not_found", "产物不存在或不可访问")
    ctx.require("private.edit" if edit else "private.read", row.project_id,
                audience="private", owner_id=row.owner_id)
    session = get_session(ctx, row.session_id)
    if session.project_id != row.project_id:
        raise Problem(409, "artifact_source_project_changed", "产物来源的项目归属已变化")
    if row.asset_version_id:
        version = get_version(ctx.db, ctx.actor, row.asset_version_id)
        if version["project_id"] != row.project_id:
            raise Problem(409, "artifact_asset_project", "引用资产版本必须属于来源会话的项目")
    return session


def artifact_detail(row):
    return {**serialize(row, ARTIFACT_FIELDS), "preview_url": row.preview_url,
            "content": row.content, "asset_download_path":
            f"/v1/assets/versions/{row.asset_version_id}/download" if row.asset_version_id else None}


def artifact_change(ctx, row, event):
    ctx.db.flush()
    metadata = {"session_id": row.session_id, "message_id": row.message_id}
    ctx.audit(event, row.project_id, row.id, metadata)
    ctx.emit(event, row.project_id, row.id, row.revision, payload=metadata,
             audience="private", owner_id=row.owner_id, participants=[row.owner_id])


@router.post("/v1/artifacts", response_model=ArtifactDetailOutput,
             openapi_extra=permission("private.edit", "artifact"))
def create_artifact(data: ArtifactInput, ctx: Context = Depends(get_context)):
    # Serialize against legacy project reassignment as well as turn promotion.
    lock_session(ctx.db, str(data.session_id))
    session = get_session(ctx, str(data.session_id))
    project_id = str(data.project_id) if data.project_id else session.project_id
    if project_id != session.project_id:
        raise Problem(409, "artifact_source_project", "产物必须与来源会话属于同一项目")
    source_message(ctx, session, data.message_id)
    row = Artifact(owner_id=ctx.actor.id, project_id=project_id,
        session_id=session.id, message_id=data.message_id, title=data.title, kind=data.kind,
        audience="private", asset_version_id=str(data.asset_version_id) if data.asset_version_id else None,
        preview_url=str(data.preview_url) if data.preview_url else None, content=data.content)
    validate_source(ctx, row, edit=True)
    ctx.db.add(row)
    artifact_change(ctx, row, "artifact.created")
    return artifact_detail(row)


@router.get("/v1/artifacts", response_model=Page[ArtifactOutput],
            openapi_extra=permission("private.read", "artifact"))
def artifacts(session_id: UUID | None = None, project_id: UUID | None = None,
              after: UUID | None = None, limit: int = Query(50, ge=1, le=100),
              ctx: Context = Depends(get_context)):
    ctx.require("private.read", owner_id=ctx.actor.id)
    query = select(Artifact).where(Artifact.owner_id == ctx.actor.id,
        or_(Artifact.project_id.is_(None),
            Artifact.project_id.in_(filter_projects(ctx.db, ctx.actor))))
    if session_id:
        get_session(ctx, str(session_id))
        query = query.where(Artifact.session_id == str(session_id))
    if project_id:
        ctx.require("private.read", str(project_id), audience="private", owner_id=ctx.actor.id)
        query = query.where(Artifact.project_id == str(project_id))
    if after:
        query = query.where(Artifact.id > str(after))
    rows = list(ctx.db.scalars(query.options(defer(Artifact.content), defer(Artifact.preview_url))
                              .order_by(Artifact.id).limit(limit + 1)))
    items = []
    for row in rows[:limit]:
        try:
            validate_source(ctx, row)
        except Problem:
            # Revoked/deleted sources must disappear even from private metadata lists.
            continue
        items.append(serialize(row, ARTIFACT_FIELDS))
    return {"items": items, "next_cursor": rows[limit - 1].id if len(rows) > limit else None}


@router.get("/v1/artifacts/{artifact_id}", response_model=ArtifactDetailOutput,
            openapi_extra=permission("private.read", "artifact"))
def artifact(artifact_id: UUID, ctx: Context = Depends(get_context)):
    row = ctx.get(Artifact, str(artifact_id))
    validate_source(ctx, row)
    return artifact_detail(row)


@router.get("/v1/artifacts/{artifact_id}/source", response_model=ArtifactSourceOutput,
            openapi_extra=permission("private.read", "artifact"))
def artifact_source(artifact_id: UUID, ctx: Context = Depends(get_context)):
    row = ctx.get(Artifact, str(artifact_id))
    session = validate_source(ctx, row)
    return {"session": summary(session), "message": source_message(ctx, session, row.message_id)}


@router.patch("/v1/artifacts/{artifact_id}", response_model=ArtifactDetailOutput,
              openapi_extra=permission("private.edit", "artifact"))
def edit_artifact(artifact_id: UUID, data: ArtifactEditInput, ctx: Context = Depends(get_context)):
    row = ctx.get(Artifact, str(artifact_id), lock=True)
    validate_source(ctx, row, edit=True)
    ctx.version(row)
    for key, value in data.model_dump(exclude_unset=True).items():
        setattr(row, key, value)
    if not (row.asset_version_id or row.preview_url or row.content):
        raise Problem(422, "artifact_content_required", "产物卡片必须保留内容或有效引用")
    row.revision += 1
    artifact_change(ctx, row, "artifact.updated")
    return artifact_detail(row)

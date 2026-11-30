from typing import Annotated, Literal

from fastapi import Depends, Query
from pydantic import Field
from sqlalchemy import select

from fde.core.api import Context, Router, Schema, get_context, permission, serialize
from fde.core.responses import Page
from fde.delivery import service
from fde.delivery.models import ReleaseManifest
from fde.delivery.responses import (
    PortalContactOutput,
    PortalMaterialRequestOutput,
    PortalProjectDetailOutput,
    PortalProjectOutput,
    PortalReleaseDetailOutput,
    PortalReleaseOutput,
    PortalRequirementOutput,
    PortalSubmissionOutput,
    ReleaseAcceptanceOutput,
    ReleaseDetailOutput,
    ReleaseOutput,
)

router = Router(tags=["delivery", "portal"])
Ctx = Annotated[Context, Depends(get_context)]


class GitCommit(Schema):
    repo_id: str = Field(min_length=1, max_length=200)
    remote: str = Field(min_length=1, max_length=2048)
    commit_sha: str = Field(pattern=r"^[0-9a-fA-F]{40}([0-9a-fA-F]{24})?$")


class ReleaseCreate(Schema):
    title: str = Field(min_length=1, max_length=200)
    notes: str = Field(default="", max_length=50000)
    asset_version_ids: list[str] = Field(default_factory=list, max_length=100)
    commits: list[GitCommit] = Field(default_factory=list, max_length=100)
    requirement_version_ids: list[str] = Field(default_factory=list, max_length=100)
    audience_principal_ids: list[str] = Field(default_factory=list, max_length=100)


class AcceptanceCreate(Schema):
    manifest_sha256: str = Field(pattern=r"^[0-9a-f]{64}$")
    decision: Literal["accept", "reject"]
    comment: str = Field(default="", max_length=20000)


@router.post(
    "/v1/projects/{project_id}/releases", response_model=ReleaseOutput, response_model_exclude_unset=True, openapi_extra=permission("project.edit", "release")
)
def create_release(project_id: str, body: ReleaseCreate, ctx: Ctx):
    return service.create_release(ctx, project_id, body)


@router.put("/v1/releases/{release_id}", response_model=ReleaseOutput, response_model_exclude_unset=True, openapi_extra=permission("project.edit", "release"))
def update_release(release_id: str, body: ReleaseCreate, ctx: Ctx):
    return service.update_release(ctx, release_id, body)


@router.get(
    "/v1/projects/{project_id}/releases", response_model=Page[ReleaseOutput], response_model_exclude_unset=True, openapi_extra=permission("project.read", "release")
)
def releases(
    project_id: str, ctx: Ctx, after: str | None = None, limit: int = Query(50, ge=1, le=100)
):
    ctx.require("project.read", project_id)
    query = (
        select(ReleaseManifest)
        .where(ReleaseManifest.project_id == project_id)
        .order_by(ReleaseManifest.id)
        .limit(limit + 1)
    )
    if after:
        query = query.where(ReleaseManifest.id > after)
    rows = ctx.db.scalars(query).all()
    return {
        "items": [serialize(row, service.RELEASE_FIELDS) for row in rows[:limit]],
        "next_cursor": rows[limit - 1].id if len(rows) > limit else None,
    }


@router.get("/v1/releases/{release_id}", response_model=ReleaseDetailOutput, response_model_exclude_unset=True, openapi_extra=permission("project.read", "release"))
def get_release(release_id: str, ctx: Ctx):
    return service.get_release_detail(ctx.db, ctx.actor, release_id)


@router.post(
    "/v1/releases/{release_id}/freeze", response_model=ReleaseOutput, response_model_exclude_unset=True, openapi_extra=permission("project.publish", "release")
)
def freeze_release(release_id: str, ctx: Ctx):
    return service.freeze_release(ctx, release_id)


@router.post(
    "/v1/releases/{release_id}/publish", response_model=ReleaseOutput, response_model_exclude_unset=True, openapi_extra=permission("project.publish", "release")
)
def publish_release(release_id: str, ctx: Ctx):
    return service.publish_release(ctx, release_id)


@router.get("/v1/portal/projects", response_model=Page[PortalProjectOutput], response_model_exclude_unset=True, openapi_extra=permission("portal.read", "portal_project"))
def portal_projects(ctx: Ctx, after: str | None = None, limit: int = Query(50, ge=1, le=100)):
    return service.portal_projects(ctx, after, limit)


@router.get(
    "/v1/portal/projects/{project_id}", response_model=PortalProjectDetailOutput, response_model_exclude_unset=True, openapi_extra=permission("portal.read", "portal_project")
)
def portal_project(project_id: str, ctx: Ctx):
    return service.portal_project(ctx.db, ctx.actor, project_id)


@router.get(
    "/v1/portal/projects/{project_id}/contacts", response_model=Page[PortalContactOutput], response_model_exclude_unset=True,
    openapi_extra=permission("portal.read", "portal_contact"),
)
def portal_contacts(
    project_id: str, ctx: Ctx, after: str | None = None, limit: int = Query(50, ge=1, le=100)
):
    return service.portal_contacts(ctx, project_id, after, limit)


@router.get(
    "/v1/portal/projects/{project_id}/submissions", response_model=Page[PortalSubmissionOutput], response_model_exclude_unset=True,
    openapi_extra=permission("portal.read", "portal_submission"),
)
def portal_submissions(
    project_id: str, ctx: Ctx, after: str | None = None, limit: int = Query(50, ge=1, le=100)
):
    return service.portal_submissions(ctx, project_id, after, limit)


@router.get(
    "/v1/portal/submissions/{submission_id}", response_model=PortalSubmissionOutput, response_model_exclude_unset=True,
    openapi_extra=permission("portal.read", "portal_submission"),
)
def portal_submission(submission_id: str, ctx: Ctx):
    return service.portal_submission(ctx.db, ctx.actor, submission_id)


@router.get(
    "/v1/portal/projects/{project_id}/material-requests", response_model=Page[PortalMaterialRequestOutput], response_model_exclude_unset=True,
    openapi_extra=permission("portal.read", "portal_material_request"),
)
def portal_material_requests(
    project_id: str, ctx: Ctx, after: str | None = None, limit: int = Query(50, ge=1, le=100)
):
    return service.portal_material_requests(ctx, project_id, after, limit)


@router.get(
    "/v1/portal/projects/{project_id}/requirements", response_model=Page[PortalRequirementOutput], response_model_exclude_unset=True,
    openapi_extra=permission("portal.read", "portal_requirement"),
)
def portal_requirements(
    project_id: str, ctx: Ctx, after: str | None = None, limit: int = Query(50, ge=1, le=100)
):
    return service.portal_requirements(ctx, project_id, after, limit)


@router.get(
    "/v1/portal/requirements/{version_id}", response_model=PortalRequirementOutput, response_model_exclude_unset=True,
    openapi_extra=permission("portal.read", "portal_requirement"),
)
def portal_requirement(version_id: str, ctx: Ctx):
    return service.portal_requirement(ctx.db, ctx.actor, version_id)


@router.post(
    "/v1/portal/requirements/{version_id}/confirm", response_model=PortalRequirementOutput, response_model_exclude_unset=True,
    openapi_extra=permission("portal.confirm", "portal_requirement"),
)
def confirm_requirement(version_id: str, ctx: Ctx):
    return service.confirm_requirement(ctx, version_id)


@router.get(
    "/v1/portal/projects/{project_id}/releases", response_model=Page[PortalReleaseOutput], response_model_exclude_unset=True,
    openapi_extra=permission("portal.read", "portal_release"),
)
def portal_releases(
    project_id: str, ctx: Ctx, after: str | None = None, limit: int = Query(50, ge=1, le=100)
):
    return service.portal_releases(ctx, project_id, after, limit)


@router.get(
    "/v1/portal/releases/{release_id}", response_model=PortalReleaseDetailOutput, response_model_exclude_unset=True, openapi_extra=permission("portal.read", "portal_release")
)
def portal_release(release_id: str, ctx: Ctx):
    return service.portal_release_detail(ctx.db, ctx.actor, release_id)


@router.post(
    "/v1/portal/releases/{release_id}/acceptance", response_model=ReleaseAcceptanceOutput, response_model_exclude_unset=True,
    openapi_extra=permission("portal.confirm", "portal_release"),
)
def accept_release(release_id: str, body: AcceptanceCreate, ctx: Ctx):
    return service.accept_release(ctx, release_id, body)

from datetime import datetime
from typing import Annotated, Literal

from fastapi import Depends, Query
from pydantic import Field
from sqlalchemy import select

from fde.core.api import Context, Router, Schema, get_context, permission, serialize
from fde.core.responses import Items, MemberOption, Page
from fde.delivery.responses import PortalProjectOutput
from fde.projects import service
from fde.projects.models import CustomerOrg, Milestone
from fde.projects.responses import (
    CustomerContactChangeOutput,
    CustomerOrgOutput,
    MembershipChangeOutput,
    MilestoneOutput,
    ProjectDetailOutput,
    ProjectMemberOutput,
    ProjectOutput,
)

router = Router(tags=["projects"])
Ctx = Annotated[Context, Depends(get_context)]


class OrgCreate(Schema):
    name: str = Field(min_length=1, max_length=200)


class ProjectCreate(Schema):
    customer_org_id: str
    name: str = Field(min_length=1, max_length=200)
    description: str = Field(default="", max_length=20000)


class ProjectUpdate(Schema):
    name: str | None = Field(default=None, min_length=1, max_length=200)
    description: str | None = Field(default=None, max_length=20000)
    status: Literal["active", "paused", "completed", "archived"] | None = None


class MemberSet(Schema):
    role: Literal["owner", "editor", "viewer", "customer_submitter", "customer_confirmer"]
    active: bool = True


class MilestoneCreate(Schema):
    title: str = Field(min_length=1, max_length=200)
    description: str = Field(default="", max_length=10000)
    due_at: datetime | None = None


class MilestoneUpdate(Schema):
    title: str | None = Field(default=None, min_length=1, max_length=200)
    description: str | None = Field(default=None, max_length=10000)
    status: Literal["planned", "in_progress", "completed", "cancelled"] | None = None
    due_at: datetime | None = None


class ProgressPublish(Schema):
    summary: str = Field(max_length=20000)
    milestone_ids: list[str] = Field(default_factory=list, max_length=100)


class ContactSet(Schema):
    active: bool = True


@router.post("/v1/customer-orgs", response_model=CustomerOrgOutput, response_model_exclude_unset=True, openapi_extra=permission("admin.manage", "customer_org"))
def create_org(body: OrgCreate, ctx: Ctx):
    ctx.require("admin.manage")
    row = CustomerOrg(name=body.name)
    ctx.db.add(row)
    service.changed(ctx, row, "project.customer_org_created")
    return serialize(row, ["id", "revision", "name"])


@router.get("/v1/customer-orgs", response_model=Page[CustomerOrgOutput], response_model_exclude_unset=True, openapi_extra=permission("admin.manage", "customer_org"))
def list_orgs(ctx: Ctx, after: str | None = None, limit: int = Query(50, ge=1, le=100)):
    ctx.require("admin.manage")
    query = select(CustomerOrg).order_by(CustomerOrg.id).limit(limit + 1)
    if after:
        query = query.where(CustomerOrg.id > after)
    rows = ctx.db.scalars(query).all()
    return {
        "items": [serialize(row, ["id", "revision", "name"]) for row in rows[:limit]],
        "next_cursor": rows[limit - 1].id if len(rows) > limit else None,
    }


@router.post("/v1/projects", response_model=ProjectOutput, response_model_exclude_unset=True, openapi_extra=permission("project.create", "project"))
def create_project(body: ProjectCreate, ctx: Ctx):
    return service.create_project(ctx, body)


@router.get("/v1/projects", response_model=Page[ProjectOutput], response_model_exclude_unset=True, openapi_extra=permission("project.read", "project"))
def list_projects(ctx: Ctx, after: str | None = None, limit: int = Query(50, ge=1, le=100)):
    return service.list_projects(ctx, after, limit)


@router.get("/v1/projects/{project_id}", response_model=ProjectDetailOutput, response_model_exclude_unset=True, openapi_extra=permission("project.read", "project"))
def get_project(project_id: str, ctx: Ctx):
    ctx.require("project.read", project_id)
    from fde.access.service import current_role

    return {**service.get_project(ctx.db, project_id), "my_role": current_role(ctx.db, ctx.actor, project_id)}


@router.patch("/v1/projects/{project_id}", response_model=ProjectOutput, response_model_exclude_unset=True, openapi_extra=permission("project.edit", "project"))
def update_project(project_id: str, body: ProjectUpdate, ctx: Ctx):
    return service.update_project(ctx, project_id, body)


@router.get(
    "/v1/projects/{project_id}/members", response_model=Items[ProjectMemberOutput], response_model_exclude_unset=True, openapi_extra=permission("project.manage", "project")
)
def members(project_id: str, ctx: Ctx):
    return service.list_members(ctx, project_id)


@router.get("/v1/projects/{project_id}/member-options", response_model=Page[MemberOption], response_model_exclude_unset=True,
            openapi_extra=permission("project.read", "member_option"))
def member_options(project_id: str, ctx: Ctx,
                   purpose: Literal["conversation", "assignee", "membership"] = "conversation",
                   kind: Literal["internal", "customer"] | None = None,
                   q: str | None = Query(None, max_length=200), after: str | None = None,
                   limit: int = Query(50, ge=1, le=100)):
    from fde.access.service import member_options as options

    return options(ctx.db, ctx.actor, project_id, purpose=purpose, kind=kind,
                   q=q, after=after, limit=limit)


@router.put(
    "/v1/projects/{project_id}/members/{principal_id}", response_model=MembershipChangeOutput, response_model_exclude_unset=True,
    openapi_extra=permission("project.manage", "project"),
)
def set_member(project_id: str, principal_id: str, body: MemberSet, ctx: Ctx):
    return service.set_member(ctx, project_id, principal_id, body)


@router.post(
    "/v1/projects/{project_id}/milestones", response_model=MilestoneOutput, response_model_exclude_unset=True, openapi_extra=permission("project.edit", "milestone")
)
def create_milestone(project_id: str, body: MilestoneCreate, ctx: Ctx):
    return service.create_milestone(ctx, project_id, body)


@router.get(
    "/v1/projects/{project_id}/milestones", response_model=Page[MilestoneOutput], response_model_exclude_unset=True, openapi_extra=permission("project.read", "milestone")
)
def milestones(
    project_id: str, ctx: Ctx, after: str | None = None, limit: int = Query(50, ge=1, le=100)
):
    ctx.require("project.read", project_id)
    query = (
        select(Milestone)
        .where(Milestone.project_id == project_id)
        .order_by(Milestone.id)
        .limit(limit + 1)
    )
    if after:
        query = query.where(Milestone.id > after)
    rows = ctx.db.scalars(query).all()
    return {
        "items": [serialize(row, service.MILESTONE_FIELDS) for row in rows[:limit]],
        "next_cursor": rows[limit - 1].id if len(rows) > limit else None,
    }


@router.patch(
    "/v1/milestones/{milestone_id}", response_model=MilestoneOutput, response_model_exclude_unset=True, openapi_extra=permission("project.edit", "milestone")
)
def update_milestone(milestone_id: str, body: MilestoneUpdate, ctx: Ctx):
    return service.update_milestone(ctx, milestone_id, body)


@router.post(
    "/v1/projects/{project_id}/publish-progress", response_model=PortalProjectOutput, response_model_exclude_unset=True,
    openapi_extra=permission("project.publish", "project"),
)
def publish_progress(project_id: str, body: ProgressPublish, ctx: Ctx):
    return service.publish_progress(ctx, project_id, body)


@router.put(
    "/v1/projects/{project_id}/customer-contacts/{principal_id}", response_model=CustomerContactChangeOutput, response_model_exclude_unset=True,
    openapi_extra=permission("project.manage", "customer_contact"),
)
def set_contact(project_id: str, principal_id: str, body: ContactSet, ctx: Ctx):
    return service.set_contact(ctx, project_id, principal_id, body)

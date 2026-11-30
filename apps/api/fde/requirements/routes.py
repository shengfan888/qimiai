from typing import Annotated, Literal

from fastapi import Depends, Query
from pydantic import Field
from sqlalchemy import select

from fde.core.api import Context, Router, Schema, get_context, permission, serialize
from fde.core.responses import Page
from fde.delivery.responses import PortalRequirementOutput, PortalSubmissionOutput
from fde.requirements import service
from fde.requirements.models import (
    Clarification,
    MaterialRequest,
    RequirementVersion,
    ScopeChange,
    Submission,
    Task,
)
from fde.requirements.responses import (
    ClarificationCreatedOutput,
    ClarificationOutput,
    MaterialRequestOutput,
    RequirementDetailOutput,
    RequirementVersionOutput,
    ScopeChangeOutput,
    SubmissionOutput,
    TaskOutput,
)

router = Router(tags=["requirements"])
Ctx = Annotated[Context, Depends(get_context)]


class SubmissionCreate(Schema):
    title: str = Field(min_length=1, max_length=200)
    body: str = Field(min_length=1, max_length=100000)
    asset_version_ids: list[str] = Field(default_factory=list, max_length=100)
    material_request_id: str | None = None


class ClarificationCreate(Schema):
    body: str = Field(min_length=1, max_length=20000)
    audience: Literal["internal", "customer"] = "internal"


class PortalClarificationCreate(Schema):
    body: str = Field(min_length=1, max_length=20000)


class RequirementCreate(Schema):
    title: str = Field(min_length=1, max_length=200)
    description: str = Field(min_length=1, max_length=100000)
    submission_id: str | None = None
    evidence: list[dict] = Field(default_factory=list, max_length=100)


class RequirementState(Schema):
    state: Literal["clarification", "pending_confirmation"]


class TaskCreate(Schema):
    title: str = Field(min_length=1, max_length=200)
    description: str = Field(default="", max_length=50000)
    requirement_version_id: str | None = None
    assignee_id: str | None = None
    asset_version_ids: list[str] = Field(default_factory=list, max_length=100)


class TaskUpdate(Schema):
    title: str | None = Field(default=None, min_length=1, max_length=200)
    description: str | None = Field(default=None, max_length=50000)
    state: (
        Literal["pending", "in_progress", "blocked", "in_review", "completed", "cancelled"] | None
    ) = None
    blocked_reason: str | None = Field(default=None, max_length=20000)
    assignee_id: str | None = None
    asset_version_ids: list[str] | None = Field(default=None, max_length=100)


class CommitCreate(Schema):
    repo_id: str = Field(min_length=1, max_length=200)
    remote: str = Field(min_length=1, max_length=2048)
    commit_sha: str = Field(pattern=r"^[0-9a-fA-F]{40}([0-9a-fA-F]{24})?$")


class ScopeCreate(Schema):
    from_version_id: str
    to_version_id: str
    reason: str = Field(min_length=1, max_length=20000)
    evidence: list[dict] = Field(default_factory=list, max_length=100)


class ScopeDecision(Schema):
    state: Literal["approved", "rejected"]


class MaterialRequestCreate(Schema):
    title: str = Field(min_length=1, max_length=200)
    instructions: str = Field(min_length=1, max_length=20000)


class MaterialRequestClose(Schema):
    state: Literal["fulfilled", "cancelled"]


def _page(ctx, model, project_id, after, limit, fields):
    ctx.require("project.read", project_id)
    query = select(model).where(model.project_id == project_id).order_by(model.id).limit(limit + 1)
    if after:
        query = query.where(model.id > after)
    rows = ctx.db.scalars(query).all()
    return {
        "items": [serialize(row, fields) for row in rows[:limit]],
        "next_cursor": rows[limit - 1].id if len(rows) > limit else None,
    }


@router.post(
    "/v1/projects/{project_id}/submissions", response_model=SubmissionOutput, response_model_exclude_unset=True, openapi_extra=permission("project.edit", "submission")
)
def submission(project_id: str, body: SubmissionCreate, ctx: Ctx):
    return service.create_submission(ctx, project_id, body)


@router.post(
    "/v1/portal/projects/{project_id}/submissions", response_model=PortalSubmissionOutput, response_model_exclude_unset=True,
    openapi_extra=permission("portal.submit", "portal_submission"),
)
def portal_submission(project_id: str, body: SubmissionCreate, ctx: Ctx):
    return service.create_submission(ctx, project_id, body, portal=True)


@router.get(
    "/v1/projects/{project_id}/submissions", response_model=Page[SubmissionOutput], response_model_exclude_unset=True, openapi_extra=permission("project.read", "submission")
)
def submissions(
    project_id: str, ctx: Ctx, after: str | None = None, limit: int = Query(50, ge=1, le=100)
):
    return _page(ctx, Submission, project_id, after, limit, service.SUBMISSION_FIELDS)


@router.get(
    "/v1/submissions/{submission_id}", response_model=SubmissionOutput, response_model_exclude_unset=True, openapi_extra=permission("project.read", "submission")
)
def submission_details(submission_id: str, ctx: Ctx):
    row = ctx.get(Submission, submission_id)
    ctx.require("project.read", row.project_id)
    return serialize(row, service.SUBMISSION_FIELDS)


@router.get(
    "/v1/submissions/{submission_id}/clarifications", response_model=Page[ClarificationOutput], response_model_exclude_unset=True,
    openapi_extra=permission("project.read", "clarification"),
)
def clarifications(
    submission_id: str, ctx: Ctx, after: str | None = None, limit: int = Query(50, ge=1, le=100)
):
    row = ctx.get(Submission, submission_id)
    ctx.require("project.read", row.project_id)
    query = (
        select(Clarification)
        .where(Clarification.submission_id == row.id)
        .order_by(Clarification.id)
        .limit(limit + 1)
    )
    if after:
        query = query.where(Clarification.id > after)
    rows = ctx.db.scalars(query).all()
    return {
        "items": [
            serialize(item, ["id", "revision", "author_id", "body", "audience", "created_at"])
            for item in rows[:limit]
        ],
        "next_cursor": rows[limit - 1].id if len(rows) > limit else None,
    }


@router.post(
    "/v1/submissions/{submission_id}/clarifications", response_model=ClarificationCreatedOutput, response_model_exclude_unset=True,
    openapi_extra=permission("project.edit", "clarification"),
)
def clarify(submission_id: str, body: ClarificationCreate, ctx: Ctx):
    return service.create_clarification(ctx, submission_id, body)


@router.post(
    "/v1/portal/submissions/{submission_id}/clarifications", response_model=ClarificationCreatedOutput, response_model_exclude_unset=True,
    openapi_extra=permission("portal.submit", "portal_submission"),
)
def portal_clarify(submission_id: str, body: PortalClarificationCreate, ctx: Ctx):
    return service.create_clarification(ctx, submission_id, body, portal=True)


@router.post(
    "/v1/projects/{project_id}/requirements", response_model=RequirementVersionOutput, response_model_exclude_unset=True,
    openapi_extra=permission("project.edit", "requirement"),
)
def create_requirement(project_id: str, body: RequirementCreate, ctx: Ctx):
    return service.create_requirement(ctx, project_id, body)


@router.get(
    "/v1/projects/{project_id}/requirements", response_model=Page[RequirementVersionOutput], response_model_exclude_unset=True,
    openapi_extra=permission("project.read", "requirement"),
)
def requirements(
    project_id: str, ctx: Ctx, after: str | None = None, limit: int = Query(50, ge=1, le=100)
):
    return _page(ctx, RequirementVersion, project_id, after, limit, service.REQUIREMENT_FIELDS)


@router.get(
    "/v1/requirements/{version_id}", response_model=RequirementDetailOutput, response_model_exclude_unset=True, openapi_extra=permission("project.read", "requirement")
)
def requirement(version_id: str, ctx: Ctx):
    return service.requirement_details(ctx, version_id)


@router.post(
    "/v1/requirements/{version_id}/versions", response_model=RequirementVersionOutput, response_model_exclude_unset=True,
    openapi_extra=permission("project.edit", "requirement"),
)
def new_version(version_id: str, body: RequirementCreate, ctx: Ctx):
    return service.new_version(ctx, version_id, body)


@router.post(
    "/v1/requirements/{version_id}/state", response_model=RequirementVersionOutput, response_model_exclude_unset=True, openapi_extra=permission("project.edit", "requirement")
)
def requirement_state(version_id: str, body: RequirementState, ctx: Ctx):
    return service.transition_requirement(ctx, version_id, body.state)


@router.post(
    "/v1/requirements/{version_id}/team-confirm", response_model=RequirementDetailOutput, response_model_exclude_unset=True,
    openapi_extra=permission("project.manage", "requirement"),
)
def team_confirm(version_id: str, ctx: Ctx):
    return service.team_confirm(ctx, version_id)


@router.post(
    "/v1/requirements/{version_id}/publish", response_model=PortalRequirementOutput, response_model_exclude_unset=True,
    openapi_extra=permission("project.publish", "requirement"),
)
def publish_requirement(version_id: str, ctx: Ctx):
    return service.publish_requirement(ctx, version_id)


@router.post("/v1/projects/{project_id}/tasks", response_model=TaskOutput, response_model_exclude_unset=True, openapi_extra=permission("project.edit", "task"))
def create_task(project_id: str, body: TaskCreate, ctx: Ctx):
    return service.create_task(ctx, project_id, body)


@router.get("/v1/projects/{project_id}/tasks", response_model=Page[TaskOutput], response_model_exclude_unset=True, openapi_extra=permission("project.read", "task"))
def tasks(
    project_id: str, ctx: Ctx, after: str | None = None, limit: int = Query(50, ge=1, le=100)
):
    return _page(ctx, Task, project_id, after, limit, service.TASK_FIELDS)


@router.get("/v1/tasks/{task_id}", response_model=TaskOutput, response_model_exclude_unset=True, openapi_extra=permission("project.read", "task"))
def task(task_id: str, ctx: Ctx):
    return service.get_task(ctx.db, ctx.actor, task_id)


@router.patch("/v1/tasks/{task_id}", response_model=TaskOutput, response_model_exclude_unset=True, openapi_extra=permission("project.edit", "task"))
def update_task(task_id: str, body: TaskUpdate, ctx: Ctx):
    return service.update_task(ctx, task_id, body)


@router.post("/v1/tasks/{task_id}/commits", response_model=TaskOutput, response_model_exclude_unset=True, openapi_extra=permission("project.edit", "task"))
def add_commit(task_id: str, body: CommitCreate, ctx: Ctx):
    return service.add_commit(ctx, task_id, body)


@router.post(
    "/v1/projects/{project_id}/scope-changes", response_model=ScopeChangeOutput, response_model_exclude_unset=True,
    openapi_extra=permission("project.edit", "scope_change"),
)
def create_scope_change(project_id: str, body: ScopeCreate, ctx: Ctx):
    return service.create_scope_change(ctx, project_id, body)


@router.get(
    "/v1/projects/{project_id}/scope-changes", response_model=Page[ScopeChangeOutput], response_model_exclude_unset=True,
    openapi_extra=permission("project.read", "scope_change"),
)
def scope_changes(
    project_id: str, ctx: Ctx, after: str | None = None, limit: int = Query(50, ge=1, le=100)
):
    return _page(ctx, ScopeChange, project_id, after, limit, service.SCOPE_FIELDS)


@router.post(
    "/v1/scope-changes/{scope_id}/decision", response_model=ScopeChangeOutput, response_model_exclude_unset=True,
    openapi_extra=permission("project.manage", "scope_change"),
)
def decide_scope(scope_id: str, body: ScopeDecision, ctx: Ctx):
    return service.decide_scope_change(ctx, scope_id, body.state)


@router.post(
    "/v1/projects/{project_id}/material-requests", response_model=MaterialRequestOutput, response_model_exclude_unset=True,
    openapi_extra=permission("project.publish", "material_request"),
)
def material_request(project_id: str, body: MaterialRequestCreate, ctx: Ctx):
    return service.create_material_request(ctx, project_id, body)


@router.get(
    "/v1/projects/{project_id}/material-requests", response_model=Page[MaterialRequestOutput], response_model_exclude_unset=True,
    openapi_extra=permission("project.read", "material_request"),
)
def material_requests(
    project_id: str, ctx: Ctx, after: str | None = None, limit: int = Query(50, ge=1, le=100)
):
    return _page(
        ctx,
        MaterialRequest,
        project_id,
        after,
        limit,
        ["id", "revision", "project_id", "title", "instructions", "state"],
    )


@router.post(
    "/v1/material-requests/{request_id}/close", response_model=MaterialRequestOutput, response_model_exclude_unset=True,
    openapi_extra=permission("project.publish", "material_request"),
)
def close_material_request(request_id: str, body: MaterialRequestClose, ctx: Ctx):
    return service.close_material_request(ctx, request_id, body.state)

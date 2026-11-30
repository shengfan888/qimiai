from datetime import timedelta
from typing import Literal

from fastapi import Depends, Query
from pydantic import Field
from sqlalchemy import select

from fde.access.service import bump_revision
from fde.core.api import Context, Router, Schema, get_context, permission, serialize
from fde.core.db import utcnow
from fde.core.errors import Problem
from fde.core.responses import Page
from fde.model_gateway.models import ModelInvocation, ProjectAIPolicy
from fde.model_gateway.responses import AIPolicyOutput, DefaultAIPolicyOutput, ModelInvocationOutput
from fde.model_gateway.service import get_policy

router = Router(tags=["ai-policy"])


class PolicyInput(Schema):
    allowed_providers: list[str] = Field(default_factory=list, max_length=20)
    allowed_regions: list[str] = Field(default_factory=list, max_length=20)
    allow_customer_data: bool = False
    allow_cloud_code: bool = False
    allowed_agents: list[Literal["codex", "claude"]] = Field(default_factory=list)
    retention_days: int = Field(30, ge=1, le=3650)
    daily_invocation_limit: int = Field(100, ge=0, le=100000)


@router.get("/v1/projects/{project_id}/ai-policy", response_model=AIPolicyOutput | DefaultAIPolicyOutput, response_model_exclude_unset=True, openapi_extra=permission("project.read", "ai_policy"))
def policy(project_id: str, ctx: Context = Depends(get_context)):
    ctx.require("project.read", project_id)
    row = get_policy(ctx.db, project_id)
    return serialize(row) if row else {"project_id": project_id, "revision": 0, **PolicyInput().model_dump()}


@router.put("/v1/projects/{project_id}/ai-policy", response_model=AIPolicyOutput, response_model_exclude_unset=True, openapi_extra=permission("project.manage", "ai_policy"))
def change_policy(project_id: str, data: PolicyInput, ctx: Context = Depends(get_context)):
    ctx.require("project.manage", project_id)
    row = get_policy(ctx.db, project_id, lock=True)
    if row:
        ctx.version(row)
        for key, value in data.model_dump().items():
            setattr(row, key, value)
        row.revision += 1
    else:
        if ctx.request.headers.get("if-match", "").strip('"') != "0":
            from fde.core.errors import Problem
            raise Problem(409, "revision_conflict", "首次策略修改须使用 If-Match: 0", current_revision=0)
        row = ProjectAIPolicy(project_id=project_id, **data.model_dump())
        ctx.db.add(row)
    rev = bump_revision(ctx.db, project_id)
    ctx.db.flush()
    ctx.audit("ai_policy.changed", project_id, row.id, {"policy_revision": rev})
    ctx.emit("policy.revised", project_id, project_id, rev)
    return serialize(row)


INVOCATION_FIELDS = ["id", "revision", "project_id", "actor_id", "provider", "model", "purpose",
                     "prompt_version", "state", "usage", "reconciliation", "created_at", "completed_at"]


@router.get("/v1/projects/{project_id}/model-invocations", response_model=Page[ModelInvocationOutput], response_model_exclude_unset=True,
            openapi_extra=permission("project.manage", "model_invocation"))
def invocations(project_id: str, after: str | None = None, limit: int = Query(50, ge=1, le=100),
                ctx: Context = Depends(get_context)):
    ctx.require("project.manage", project_id)
    query = select(ModelInvocation).where(ModelInvocation.project_id == project_id)
    if after:
        query = query.where(ModelInvocation.id > after)
    rows = list(ctx.db.scalars(query.order_by(ModelInvocation.id).limit(limit + 1)))
    return {"items": [serialize(row, INVOCATION_FIELDS) for row in rows[:limit]],
            "next_cursor": rows[limit - 1].id if len(rows) > limit else None}


class ReconciliationInput(Schema):
    outcome: Literal["completed", "not_executed"]
    provider_reference: str = Field(min_length=1, max_length=200, pattern=r"^[A-Za-z0-9_.:/-]+$")


@router.post("/v1/model-invocations/{invocation_id}/reconcile", response_model=ModelInvocationOutput, response_model_exclude_unset=True,
             openapi_extra=permission("project.manage", "model_invocation"))
def reconcile(invocation_id: str, data: ReconciliationInput, ctx: Context = Depends(get_context)):
    row = ctx.get(ModelInvocation, invocation_id)
    ctx.require("project.manage", row.project_id)
    row = ctx.get(ModelInvocation, invocation_id, lock=True)
    ctx.version(row)
    if row.state != "unknown" and not (row.state == "sent" and row.created_at < utcnow() - timedelta(hours=1)):
        raise Problem(409, "invocation_not_reconcilable", "仅可对账未知结果或超过一小时未结束的调用")
    row.reconciliation = {**data.model_dump(), "actor_id": ctx.actor.id, "at": utcnow().isoformat()}
    row.state, row.revision = "reconciled", row.revision + 1
    ctx.audit("model.invocation_reconciled", row.project_id, row.id, {"outcome": data.outcome})
    # Preserve call_key. Even a 'not_executed' finding never makes this request replayable.
    return serialize(row, INVOCATION_FIELDS)

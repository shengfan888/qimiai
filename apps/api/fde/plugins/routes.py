from fastapi import Depends, Query
from pydantic import Field
from sqlalchemy import select

from fde.core.api import Context, Router, Schema, get_context, permission, serialize
from fde.core.errors import Problem
from fde.core.responses import Items, Page
from fde.plugins.models import AgentRun, Confirmation
from fde.plugins.responses import (
    AgentCancelledOutput,
    AgentComparisonOutput,
    AgentRunDetailOutput,
    AgentRunOutput,
    CandidateConfirmationOutput,
    PluginManifestOutput,
)
from fde.plugins.service import MANIFEST
from fde.processing.service import cancel, enqueue, workflow_status

router = Router(tags=["plugins"])


class RunInput(Schema):
    project_id: str
    version_ids: list[str] = Field(min_length=1, max_length=10)
    provider: str = Field(min_length=1, max_length=100)
    model: str = Field(min_length=1, max_length=200)


@router.get("/v1/plugins", response_model=Items[PluginManifestOutput], response_model_exclude_unset=True, openapi_extra=permission("private.read", "plugin"))
def manifests(ctx: Context = Depends(get_context)):
    return {"items": [MANIFEST]}


@router.post("/v1/agent-runs", response_model=AgentRunOutput, response_model_exclude_unset=True, openapi_extra=permission("project.edit", "agent_run"))
def create_run(data: RunInput, ctx: Context = Depends(get_context)):
    return _create_run(data, ctx)


def _create_run(data, ctx, rerun_of=None):
    from fde.assets.service import get_version

    ctx.require("project.edit", data.project_id)
    for version_id in data.version_ids:
        version = get_version(ctx.db, ctx.actor, version_id)
        if version["project_id"] != data.project_id:
            raise Problem(403, "plugin_input_scope", "插件输入超出本项目范围")
    row = AgentRun(**data.model_dump(), owner_id=ctx.actor.id,
                   plugin=MANIFEST["id"], plugin_version=MANIFEST["version"],
                   result_metadata={"rerun_of": rerun_of} if rerun_of else {})
    ctx.db.add(row)
    ctx.db.flush()
    job = enqueue(ctx.db, kind="plugin.requirements", project_id=data.project_id,
        actor_id=ctx.actor.id, payload={"run_id": row.id}, idempotency_key=row.id)
    row.job_id = job["id"]
    ctx.audit("plugin.requested", data.project_id, row.id)
    return serialize(row)


@router.get("/v1/agent-runs/{run_id}", response_model=AgentRunDetailOutput, response_model_exclude_unset=True, openapi_extra=permission("project.read", "agent_run"))
def get_run(run_id: str, ctx: Context = Depends(get_context)):
    row = _read_run(run_id, ctx)
    return _run_response(row, ctx)


def _read_run(run_id, ctx):
    from fde.assets.service import get_version

    row = ctx.get(AgentRun, run_id)
    ctx.require("project.read", row.project_id)
    for version_id in row.version_ids:
        get_version(ctx.db, ctx.actor, version_id)
    return row


def _run_response(row, ctx):
    result = serialize(row)
    status = workflow_status(ctx.db, row.job_id) if row.job_id else None
    result["job"] = status
    if row.state == "queued" and status:
        result["state"] = {"dead": "failed", "cancelled": "cancelled", "leased": "running"}.get(
            status["state"], row.state)
    return result


@router.get("/v1/agent-runs", response_model=Page[AgentRunDetailOutput], response_model_exclude_unset=True, openapi_extra=permission("project.read", "agent_run"))
def list_runs(project_id: str, after: str | None = None, limit: int = Query(50, ge=1, le=100),
              ctx: Context = Depends(get_context)):
    ctx.require("project.read", project_id)
    query = select(AgentRun).where(AgentRun.project_id == project_id)
    if after:
        query = query.where(AgentRun.id > after)
    # Runs may have private sources. Filter before counting the visible page.
    items, cursor = [], after
    for row in ctx.db.scalars(query.order_by(AgentRun.id)):
        try:
            _read_run(row.id, ctx)
        except Problem as exc:
            if exc.status not in {403, 404, 410}:
                raise
            continue
        if len(items) == limit:
            return {"items": items, "next_cursor": cursor}
        items.append(_run_response(row, ctx))
        cursor = row.id
    return {"items": items, "next_cursor": None}


class RerunInput(Schema):
    provider: str = Field(min_length=1, max_length=100)
    model: str = Field(min_length=1, max_length=200)


@router.post("/v1/agent-runs/{run_id}/rerun", response_model=AgentRunOutput, response_model_exclude_unset=True, openapi_extra=permission("project.edit", "agent_run"))
def rerun(run_id: str, data: RerunInput, ctx: Context = Depends(get_context)):
    source = _read_run(run_id, ctx)
    return _create_run(RunInput(project_id=source.project_id, version_ids=source.version_ids,
                               **data.model_dump()), ctx, rerun_of=source.id)


@router.get("/v1/agent-runs/{run_id}/comparison", response_model=AgentComparisonOutput, response_model_exclude_unset=True, openapi_extra=permission("project.read", "agent_run"))
def compare(run_id: str, other_run_id: str, ctx: Context = Depends(get_context)):
    left, right = _read_run(run_id, ctx), _read_run(other_run_id, ctx)
    if left.project_id != right.project_id or sorted(left.version_ids) != sorted(right.version_ids):
        raise Problem(422, "comparison_input_mismatch", "只可比较同项目同原件版本的处理结果")
    if any(row.state not in {"review_required", "confirmed"} for row in (left, right)):
        raise Problem(409, "comparison_not_ready", "两个结果均完成后才可比较")
    left_hash, right_hash = (row.result_metadata.get("input_sha256") for row in (left, right))
    return {"left": _run_response(left, ctx), "right": _run_response(right, ctx),
            "same_processed_input": bool(left_hash and right_hash and left_hash == right_hash),
            "same_candidates": left.candidates == right.candidates,
            "confirmed_facts_unchanged": True}


@router.post("/v1/agent-runs/{run_id}/cancel", response_model=AgentCancelledOutput, response_model_exclude_unset=True, openapi_extra=permission("project.edit", "agent_run"))
def cancel_run(run_id: str, ctx: Context = Depends(get_context)):
    row = ctx.get(AgentRun, run_id)
    ctx.require("private.edit", row.project_id, audience="private", owner_id=row.owner_id)
    cancel(ctx.db, row.job_id, ctx.actor)
    row = ctx.get(AgentRun, run_id, lock=True)
    ctx.version(row)
    if row.state == "confirmed":
        raise Problem(409, "plugin_already_confirmed", "已经确认的业务事实不能通过取消插件改变")
    row.state, row.revision = "cancelled", row.revision + 1
    ctx.audit("plugin.cancelled", row.project_id, row.id)
    return serialize(row, ["id", "state", "revision"])


class ConfirmInput(Schema):
    candidate_index: int = Field(ge=0, le=29)
    title: str = Field(min_length=1, max_length=200)
    description: str = Field(max_length=10000)


@router.post("/v1/agent-runs/{run_id}/confirm", response_model=CandidateConfirmationOutput, response_model_exclude_unset=True, openapi_extra=permission("project.manage", "agent_run"))
def confirm(run_id: str, data: ConfirmInput, ctx: Context = Depends(get_context)):
    from fde.assets.service import get_version
    from fde.requirements.service import create_candidate_requirement, create_task_for_requirement

    row = ctx.get(AgentRun, run_id)
    ctx.require("project.manage", row.project_id)
    row = ctx.get(AgentRun, run_id, lock=True)
    ctx.version(row)
    if row.state not in {"review_required", "confirmed"} or data.candidate_index >= len(row.candidates):
        raise Problem(409, "candidate_unavailable", "候选结果尚不可确认")
    previous = ctx.db.scalar(select(Confirmation).where(Confirmation.run_id == run_id,
                            Confirmation.candidate_index == data.candidate_index))
    if previous:
        return serialize(previous)
    for version_id in row.version_ids:
        get_version(ctx.db, ctx.actor, version_id)
    candidate = row.candidates[data.candidate_index]
    requirement = create_candidate_requirement(ctx, row.project_id, data.title,
        data.description, candidate["evidence"], row.id)
    requirement_id = requirement.get("version_id", requirement["id"])
    task = create_task_for_requirement(ctx, row.project_id, requirement_id,
                                      data.title, data.description, row.id)
    confirmation = Confirmation(run_id=row.id, candidate_index=data.candidate_index,
        requirement_version_id=requirement_id, task_id=task["id"], actor_id=ctx.actor.id)
    ctx.db.add(confirmation)
    row.state, row.revision = "confirmed", row.revision + 1
    ctx.db.flush()
    ctx.audit("plugin.candidate_confirmed", row.project_id, row.id)
    return serialize(confirmation)

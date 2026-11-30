from types import SimpleNamespace
from typing import Annotated, Literal
from uuid import UUID

from fastapi import Depends, Query
from pydantic import Field
from sqlalchemy import select

from fde.core.api import Context, Router, Schema, get_context, permission, serialize
from fde.core.db import utcnow
from fde.core.errors import Problem
from fde.core.responses import Page
from fde.projects.brief_models import ProjectBriefProposal, ProjectLivingBrief
from fde.projects.brief_responses import (
    BriefContent,
    ProjectBriefProposalOutput,
    ProjectLivingBriefOutput,
)

router = Router(tags=["project-briefs"])
Ctx = Annotated[Context, Depends(get_context)]
PROPOSAL_FIELDS = list(ProjectBriefProposalOutput.model_fields)
BROWSER_WRITE = {**permission("project.edit", "project_brief"), "x-browser-only": True}


class BriefProposalInput(Schema):
    base_revision: int = Field(ge=0, le=2**31 - 1)
    content: BriefContent
    rationale: str = Field(default="", max_length=1000)
    source: Literal["human", "ai"] = "ai"


class BriefProposalDecision(Schema):
    decision: Literal["accept", "reject"]


def _require_browser(ctx):
    # AuthorizedRoute also enforces x-browser-only before looking up replay caches.
    if ctx.actor.device_id or not ctx.actor.session_id:
        raise Problem(403, "browser_session_required", "请在已登录的工作台中人工编辑或确认简报")


def _brief(ctx, project_id, *, lock=False):
    query = select(ProjectLivingBrief).where(ProjectLivingBrief.project_id == project_id)
    if lock:
        query = query.with_for_update()
    return ctx.db.scalar(query.execution_options(populate_existing=lock))


def _output(project_id, row):
    if row is None:
        return {"project_id": project_id, "revision": 0, **BriefContent().model_dump(),
                "updated_by": None, "updated_at": None, "accepted_proposal_id": None}
    return {"project_id": project_id, "revision": row.revision, **row.content,
            "updated_by": row.updated_by, "updated_at": row.updated_at,
            "accepted_proposal_id": row.accepted_proposal_id}


def _save(ctx, project_id, content, row, *, proposal_id=None):
    if row is None:
        row = ProjectLivingBrief(project_id=project_id, content=content, updated_by=ctx.actor.id,
                                 accepted_proposal_id=proposal_id)
        ctx.db.add(row)
    else:
        row.content, row.updated_by = content, ctx.actor.id
        row.accepted_proposal_id = proposal_id
        row.revision += 1
    ctx.db.flush()
    ctx.audit("project.brief_updated", project_id, row.id,
              {"revision": row.revision, "proposal_id": proposal_id})
    ctx.emit("project.brief_updated", project_id, row.id, row.revision)
    return row


@router.get("/v1/projects/{project_id}/brief", response_model=ProjectLivingBriefOutput,
            openapi_extra=permission("project.read", "project_brief"))
def project_brief(project_id: UUID, ctx: Ctx):
    identifier = str(project_id)
    ctx.require("project.read", identifier)
    return _output(identifier, _brief(ctx, identifier))


@router.put("/v1/projects/{project_id}/brief", response_model=ProjectLivingBriefOutput,
            openapi_extra=BROWSER_WRITE)
def edit_project_brief(project_id: UUID, data: BriefContent, ctx: Ctx):
    """Human full replacement, capped at 2,400 text characters. Use If-Match: 0 initially."""
    identifier = str(project_id)
    _require_browser(ctx)
    # Project authorization locks its policy row, serializing first brief insertion as well.
    ctx.require("project.edit", identifier)
    row = _brief(ctx, identifier, lock=True)
    ctx.version(row if row else SimpleNamespace(revision=0))
    return _output(identifier, _save(ctx, identifier, data.model_dump(), row))


@router.post("/v1/projects/{project_id}/brief/proposals", response_model=ProjectBriefProposalOutput,
             openapi_extra=permission("project.edit", "project_brief_proposal"))
def propose_brief(project_id: UUID, data: BriefProposalInput, ctx: Ctx):
    """Proposals never change the effective brief. Device provenance is server-derived."""
    identifier = str(project_id)
    ctx.require("project.edit", identifier)
    if ctx.actor.device_id and data.source == "human":
        raise Problem(403, "human_source_forbidden", "设备提交只能作为待确认提议")
    current = _brief(ctx, identifier, lock=True)
    revision = current.revision if current else 0
    if data.base_revision != revision:
        raise Problem(409, "revision_conflict", "项目简报已变化，请基于最新内容重新提议",
                      current_revision=revision)
    row = ProjectBriefProposal(project_id=identifier, base_revision=revision,
        content=data.content.model_dump(), rationale=data.rationale,
        source="device" if ctx.actor.device_id else data.source,
        proposed_by=ctx.actor.id, source_device_id=ctx.actor.device_id)
    ctx.db.add(row)
    ctx.db.flush()
    ctx.audit("project.brief_proposed", identifier, row.id,
              {"base_revision": revision, "source": row.source})
    ctx.emit("project.brief_proposed", identifier, row.id, row.revision)
    return serialize(row, PROPOSAL_FIELDS)


@router.get("/v1/projects/{project_id}/brief/proposals",
            response_model=Page[ProjectBriefProposalOutput],
            openapi_extra=permission("project.read", "project_brief_proposal"))
def brief_proposals(project_id: UUID, ctx: Ctx,
                    state: Literal["pending", "accepted", "rejected"] | None = "pending",
                    after: UUID | None = None, limit: int = Query(20, ge=1, le=100)):
    identifier = str(project_id)
    ctx.require("project.read", identifier)
    query = select(ProjectBriefProposal).where(ProjectBriefProposal.project_id == identifier)
    if state:
        query = query.where(ProjectBriefProposal.state == state)
    if after:
        query = query.where(ProjectBriefProposal.id > str(after))
    rows = ctx.db.scalars(query.order_by(ProjectBriefProposal.id).limit(limit + 1)).all()
    return {"items": [serialize(row, PROPOSAL_FIELDS) for row in rows[:limit]],
            "next_cursor": rows[limit - 1].id if len(rows) > limit else None}


@router.post("/v1/projects/{project_id}/brief/proposals/{proposal_id}/decision",
             response_model=ProjectBriefProposalOutput, openapi_extra=BROWSER_WRITE)
def decide_brief(project_id: UUID, proposal_id: UUID, data: BriefProposalDecision, ctx: Ctx):
    """If-Match applies to the proposal; acceptance also checks its original brief revision."""
    identifier = str(project_id)
    _require_browser(ctx)
    ctx.require("project.edit", identifier)
    row = ctx.db.scalar(select(ProjectBriefProposal).where(
        ProjectBriefProposal.id == str(proposal_id), ProjectBriefProposal.project_id == identifier)
        .with_for_update().execution_options(populate_existing=True))
    if row is None:
        raise Problem(404, "brief_proposal_not_found", "提议不存在或不可访问")
    ctx.version(row)
    if row.state != "pending":
        raise Problem(409, "brief_proposal_decided", "这份提议已处理")
    if data.decision == "accept":
        current = _brief(ctx, identifier, lock=True)
        revision = current.revision if current else 0
        if row.base_revision != revision:
            raise Problem(409, "revision_conflict", "简报已更新，请重新审阅并提交新提议",
                          current_revision=revision)
        # Revalidate persisted proposal content before promoting it to effective context.
        content = BriefContent.model_validate(row.content).model_dump()
        current = _save(ctx, identifier, content, current, proposal_id=row.id)
        row.applied_revision = current.revision
    row.state = "accepted" if data.decision == "accept" else "rejected"
    row.decided_by, row.decided_at = ctx.actor.id, utcnow()
    row.revision += 1
    ctx.db.flush()
    ctx.audit("project.brief_proposal_decided", identifier, row.id,
              {"decision": data.decision, "applied_revision": row.applied_revision})
    ctx.emit("project.brief_proposal_decided", identifier, row.id, row.revision)
    return serialize(row, PROPOSAL_FIELDS)

from sqlalchemy import and_, or_, select
from sqlalchemy.orm import defer

from fde.access.service import filter_projects
from fde.core.api import serialize
from fde.core.errors import Problem
from fde.personas.builtins import BUILTINS
from fde.personas.models import Persona
from fde.personas.responses import PersonaDetailOutput, PersonaSummaryOutput

SUMMARY_FIELDS = list(PersonaSummaryOutput.model_fields)
DETAIL_FIELDS = list(PersonaDetailOutput.model_fields)


def authorize_persona(ctx, row, *, write=False):
    if row.scope == "private":
        if row.owner_id != ctx.actor.id:
            raise Problem(404, "persona_not_found", "角色不存在或不可访问")
        ctx.require("private.edit" if write else "private.read", owner_id=row.owner_id)
    elif row.scope == "project":
        ctx.require("project.edit" if write else "project.read", row.project_id)
    elif write:
        ctx.require("admin.manage")
    else:
        ctx.require("private.read", owner_id=ctx.actor.id)


def detail(ctx, persona_id):
    if persona_id in BUILTINS:
        ctx.require("private.read", owner_id=ctx.actor.id)
        return BUILTINS[persona_id]
    row = ctx.get(Persona, persona_id)
    authorize_persona(ctx, row)
    return serialize(row, DETAIL_FIELDS)


def list_personas(ctx, *, project_id=None, scope=None, after=None, limit=50,
                  include_archived=False):
    ctx.require("private.read", owner_id=ctx.actor.id)
    if project_id:
        ctx.require("project.read", project_id)
    projects = [project_id] if project_id else filter_projects(ctx.db, ctx.actor)
    query = select(Persona).where(or_(
        and_(Persona.scope == "private", Persona.owner_id == ctx.actor.id),
        Persona.scope == "team",
        and_(Persona.scope == "project", Persona.project_id.in_(projects))))
    if scope:
        query = query.where(Persona.scope == scope)
    if not include_archived:
        query = query.where(Persona.archived.is_(False))
    if after:
        query = query.where(Persona.id > after)
    rows = ctx.db.scalars(query.options(defer(Persona.core_charter),
        defer(Persona.workflow_rules), defer(Persona.playbook_markdown))
        .order_by(Persona.id).limit(limit + 1)).all()
    summaries = [serialize(row, SUMMARY_FIELDS) for row in rows]
    if scope in (None, "builtin"):
        summaries.extend({field: item[field] for field in SUMMARY_FIELDS}
                         for item in BUILTINS.values() if not after or item["id"] > after)
    summaries.sort(key=lambda item: item["id"])
    return {"items": summaries[:limit],
            "next_cursor": summaries[limit - 1]["id"] if len(summaries) > limit else None}


def changed(ctx, row, event):
    ctx.db.flush()
    # Audit and events carry metadata, never a private charter or playbook.
    ctx.audit(event, row.project_id, row.id, {"scope": row.scope, "revision": row.revision})
    if row.scope == "project":
        ctx.emit(event, row.project_id, row.id, row.revision)
    else:
        ctx.emit(event, None, row.id, row.revision, audience="private", owner_id=ctx.actor.id)

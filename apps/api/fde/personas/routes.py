from typing import Annotated, Literal
from uuid import UUID

from fastapi import Depends, Query
from pydantic import Field, model_validator

from fde.core.api import Context, Router, Schema, get_context, permission, serialize
from fde.core.errors import Problem
from fde.core.responses import Page
from fde.personas import service
from fde.personas.builtins import BUILTINS
from fde.personas.models import Persona
from fde.personas.responses import (
    PersonaDetailOutput,
    PersonaScope,
    PersonaSummaryOutput,
    ThinkingEffort,
)

router = Router(tags=["personas"])
Ctx = Annotated[Context, Depends(get_context)]
Rule = Annotated[str, Field(min_length=1, max_length=500)]


class PersonaContent(Schema):
    name: str = Field(min_length=1, max_length=100)
    description: str = Field(default="", max_length=500)
    core_charter: str = Field(min_length=1, max_length=2400)
    workflow_rules: list[Rule] = Field(default_factory=list, max_length=20)
    playbook_markdown: str = Field(default="", max_length=30000)
    recommended_thinking_effort: ThinkingEffort | None = None


class PersonaCreate(PersonaContent):
    scope: Literal["private", "project", "team"] = "private"
    project_id: UUID | None = None

    @model_validator(mode="after")
    def project_scope(self):
        if (self.scope == "project") != (self.project_id is not None):
            raise ValueError("Only project personas must specify project_id")
        return self


class PersonaUpdate(Schema):
    name: str | None = Field(default=None, min_length=1, max_length=100)
    description: str | None = Field(default=None, max_length=500)
    core_charter: str | None = Field(default=None, min_length=1, max_length=2400)
    workflow_rules: list[Rule] | None = Field(default=None, max_length=20)
    playbook_markdown: str | None = Field(default=None, max_length=30000)
    recommended_thinking_effort: ThinkingEffort | None = None
    archived: bool | None = None

    @model_validator(mode="after")
    def nonnullable_fields(self):
        if any(value is None for key, value in self.model_dump(exclude_unset=True).items()
               if key != "recommended_thinking_effort"):
            raise ValueError("Only recommended_thinking_effort may be null")
        return self


@router.get("/v1/personas", response_model=Page[PersonaSummaryOutput],
            openapi_extra=permission("private.read", "persona"))
def personas(ctx: Ctx, project_id: UUID | None = None, scope: PersonaScope | None = None,
             after: str | None = Query(None, max_length=100),
             limit: int = Query(50, ge=1, le=100), include_archived: bool = False):
    """Return summaries only; project_id narrows project roles alongside personal/shared roles."""
    return service.list_personas(ctx, project_id=str(project_id) if project_id else None,
        scope=scope, after=after, limit=limit, include_archived=include_archived)


@router.get("/v1/personas/{persona_id}", response_model=PersonaDetailOutput,
            openapi_extra=permission("private.read", "persona"))
def persona(persona_id: str, ctx: Ctx):
    return service.detail(ctx, persona_id)


@router.post("/v1/personas", response_model=PersonaDetailOutput,
             openapi_extra=permission("private.edit", "persona"))
def create_persona(data: PersonaCreate, ctx: Ctx):
    """Create a personal copy or a shared role. Team writes require administrator reauthentication."""
    payload = data.model_dump(mode="json")
    row = Persona(owner_id=ctx.actor.id, **payload)
    service.authorize_persona(ctx, row, write=True)
    ctx.db.add(row)
    service.changed(ctx, row, "persona.created")
    return serialize(row, service.DETAIL_FIELDS)


@router.patch("/v1/personas/{persona_id}", response_model=PersonaDetailOutput,
              openapi_extra=permission("private.edit", "persona"))
def update_persona(persona_id: str, data: PersonaUpdate, ctx: Ctx):
    """Edit content or archive. Scope is immutable; create a copy to share elsewhere."""
    if persona_id in BUILTINS:
        raise Problem(409, "builtin_persona_immutable", "内置角色只读，请创建自定义副本")
    row = ctx.get(Persona, persona_id, lock=True)
    service.authorize_persona(ctx, row, write=True)
    ctx.version(row)
    updates = data.model_dump(exclude_unset=True)
    for key, value in updates.items():
        setattr(row, key, value)
    if updates:
        row.revision += 1
        service.changed(ctx, row, "persona.updated")
    return serialize(row, service.DETAIL_FIELDS)

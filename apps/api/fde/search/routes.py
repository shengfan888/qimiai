from fastapi import Depends, Query
from pydantic import Field
from sqlalchemy import select

from fde.core.api import Context, Router, Schema, get_context, permission
from fde.core.responses import Items, Page
from fde.processing.responses import JobOutput
from fde.search import service
from fde.search.models import IndexGeneration
from fde.search.responses import (
    SearchHitOutput,
    SearchIndexListOutput,
    SearchIndexOutput,
    SemanticHitOutput,
)

router = Router(tags=["search"])


class Reindex(Schema):
    index_version: str = Field(min_length=1, max_length=100, pattern=r"^[A-Za-z0-9_.-]+$")
    config: dict | None = None


@router.get("/v1/search", response_model=Page[SearchHitOutput], response_model_exclude_unset=True, openapi_extra=permission("project.read", "search"))
def query(q: str = Query(min_length=1, max_length=200), project_id: str | None = None,
          limit: int = Query(20, ge=1, le=100), after: str | None = None,
          ctx: Context = Depends(get_context)):
    return service.query(ctx.db, ctx.actor, q, project_id=project_id, limit=limit, after=after)


@router.post("/v1/projects/{project_id}/search/reindex", response_model=JobOutput, response_model_exclude_unset=True, openapi_extra=permission("project.edit", "search"))
def rebuild(project_id: str, data: Reindex, ctx: Context = Depends(get_context)):
    from fde.processing.service import enqueue
    ctx.require("project.edit", project_id)
    return enqueue(ctx.db, kind="search.reindex", project_id=project_id, actor_id=ctx.actor.id,
                   payload={"project_id": project_id, "index_version": data.index_version, "config": data.config},
                   idempotency_key=f"reindex:{project_id}:{data.index_version}")


@router.get("/v1/projects/{project_id}/search/indexes", response_model=Page[SearchIndexListOutput], response_model_exclude_unset=True, openapi_extra=permission("project.read", "search"))
def indexes(project_id: str, limit: int = Query(50, ge=1, le=100), after: str | None = None,
            ctx: Context = Depends(get_context)):
    ctx.require("project.read", project_id)
    stmt = select(IndexGeneration).where(IndexGeneration.project_id == project_id)
    if after:
        stmt = stmt.where(IndexGeneration.id > after)
    rows = ctx.db.scalars(stmt.order_by(IndexGeneration.id).limit(limit + 1)).all()
    return {"items": [{**service.generation_dict(row), "tokenizer": row.tokenizer} for row in rows[:limit]],
            "next_cursor": rows[limit - 1].id if len(rows) > limit else None}


@router.post("/v1/search/indexes/{generation_id}/activate", response_model=SearchIndexOutput, response_model_exclude_unset=True, openapi_extra=permission("project.edit", "search"))
def activate(generation_id: str, ctx: Context = Depends(get_context)):
    return service.activate(ctx, generation_id)


class SemanticQuery(Schema):
    project_id: str
    query: str = Field(min_length=1, max_length=1000)
    provider: str = Field(min_length=1, max_length=100)
    model: str = Field(min_length=1, max_length=200)
    limit: int = Field(default=20, ge=1, le=100)


@router.post("/v1/search/semantic", response_model=Items[SemanticHitOutput], response_model_exclude_unset=True, openapi_extra=permission("project.read", "search"))
def semantic(data: SemanticQuery, ctx: Context = Depends(get_context)):
    from fde.model_gateway.service import invoke

    ctx.require("project.read", data.project_id)
    result = invoke(ctx.db, ctx.actor, data.project_id, "embedding", data.provider, data.model,
                    {"text": data.query})
    try:
        vector = result["output"][0]["embedding"]
    except (TypeError, KeyError, IndexError):
        from fde.core.errors import Problem
        raise Problem(422, "embedding_invalid", "模型未返回约定的查询向量") from None
    return service.semantic_query(ctx.db, ctx.actor, data.project_id,
                                  data.provider, data.model, vector, data.limit)

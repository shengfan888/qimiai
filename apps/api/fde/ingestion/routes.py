from typing import Literal

from fastapi import Depends, Query
from pydantic import Field
from sqlalchemy import select

from fde.assets.service import get_version
from fde.core.api import Context, Router, Schema, get_context, permission
from fde.core.db import new_id
from fde.core.errors import Problem
from fde.ingestion.evidence import EvidenceSpan
from fde.ingestion.models import ProcessingResult
from fde.ingestion.responses import ProcessingResultOutput, ProcessingResultPageOutput
from fde.ingestion.service import adopt_result, create_correction, result_dict, selected_evidence
from fde.processing.responses import JobOutput

router = Router(tags=["ingestion"])


class ModelRequest(Schema):
    purpose: Literal["ocr", "asr", "classification", "summary", "embedding"]
    project_id: str
    provider: str = Field(min_length=1, max_length=100)
    model: str = Field(min_length=1, max_length=255)
    generation_id: str | None = None
    pages: list[int] | None = Field(default=None, max_length=20)


class Correction(Schema):
    text: str | None = Field(default=None, min_length=1, max_length=100000)
    spans: list[EvidenceSpan] | None = Field(default=None, min_length=1, max_length=10000)
    note: str = Field(min_length=1, max_length=2000)


class Adopt(Schema):
    note: str = Field(min_length=1, max_length=2000)


@router.post("/v1/assets/versions/{version_id}/parse", response_model=JobOutput, response_model_exclude_unset=True, openapi_extra=permission("project.edit", "asset_version"))
def reparse(version_id: str, ctx: Context = Depends(get_context)):
    from fde.processing.service import enqueue
    version = get_version(ctx.db, ctx.actor, version_id)
    if version["audience"] == "internal":
        ctx.require("project.edit", version["project_id"])
    else:
        ctx.require("private.edit", audience="private", owner_id=version["owner_id"], participants=version["participants"])
    return enqueue(ctx.db, kind="ingestion.parse", project_id=version["project_id"], actor_id=ctx.actor.id,
                   payload={"version_id": version_id}, idempotency_key=f"reparse:{version_id}:{new_id()}")


@router.get("/v1/assets/versions/{version_id}/processing-results", response_model=ProcessingResultPageOutput, response_model_exclude_unset=True, openapi_extra=permission("project.read", "asset_version"))
def results(version_id: str, limit: int = Query(50, ge=1, le=100), after: str | None = None,
            ctx: Context = Depends(get_context)):
    get_version(ctx.db, ctx.actor, version_id)
    stmt = select(ProcessingResult).where(ProcessingResult.version_id == version_id, ProcessingResult.status != "invalidated")
    if after:
        stmt = stmt.where(ProcessingResult.id > after)
    rows = ctx.db.scalars(stmt.order_by(ProcessingResult.id).limit(limit + 1)).all()
    return {"items": [result_dict(row) for row in rows[:limit]],
            "next_cursor": rows[limit - 1].id if len(rows) > limit else None,
            "selected_result_id": selected_evidence(ctx.db, ctx.actor, version_id)["result_id"]}


@router.post("/v1/assets/versions/{version_id}/model-jobs", response_model=JobOutput, response_model_exclude_unset=True, openapi_extra=permission("project.edit", "asset_version"))
def model_job(version_id: str, data: ModelRequest, ctx: Context = Depends(get_context)):
    from fde.processing.service import enqueue
    version = get_version(ctx.db, ctx.actor, version_id)
    ctx.require("project.edit", data.project_id)
    if version["project_id"] and version["project_id"] != data.project_id:
        raise Problem(403, "model_project_mismatch", "Select the source project's model policy.")
    if data.generation_id and data.purpose != "embedding":
        raise Problem(422, "generation_requires_embedding", "A target index generation is valid only for embedding jobs.")
    if data.generation_id:
        from fde.search.service import generation_source
        generation_source(ctx.db, ctx.actor, data.generation_id, version_id)
    return enqueue(ctx.db, kind="ingestion.model", project_id=data.project_id, actor_id=ctx.actor.id,
                   payload={"version_id": version_id, "purpose": data.purpose, "provider": data.provider, "model": data.model,
                            "generation_id": data.generation_id, "pages": data.pages},
                   idempotency_key=f"model:{version_id}:{new_id()}", max_attempts=1)


@router.post("/v1/ingestion/results/{result_id}/corrections", response_model=ProcessingResultOutput, response_model_exclude_unset=True, openapi_extra=permission("project.edit", "processing_result"))
def correction(result_id: str, data: Correction, ctx: Context = Depends(get_context)):
    source = ctx.db.get(ProcessingResult, result_id)
    if source is None or source.status == "invalidated":
        raise Problem(404, "processing_result_not_found", "Processing result not found.")
    version = get_version(ctx.db, ctx.actor, source.version_id)
    if version["audience"] == "internal":
        ctx.require("project.edit", version["project_id"])
    else:
        ctx.require("private.edit", audience="private", owner_id=version["owner_id"], participants=version["participants"])
    spans = [span.model_dump(exclude_none=True) for span in data.spans] if data.spans else None
    return create_correction(ctx, source, spans, data.text, data.note)


@router.post("/v1/ingestion/results/{result_id}/adopt", response_model=ProcessingResultOutput, response_model_exclude_unset=True, openapi_extra=permission("project.edit", "processing_result"))
def adopt(result_id: str, data: Adopt, ctx: Context = Depends(get_context)):
    return adopt_result(ctx, result_id, data.note)

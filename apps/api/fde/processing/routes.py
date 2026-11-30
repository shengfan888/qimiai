from fastapi import Depends
from sqlalchemy import select

from fde.core.api import Context, Router, get_context, permission, serialize
from fde.core.responses import Items
from fde.processing.models import Job
from fde.processing.responses import JobCancelledOutput, JobSummaryOutput
from fde.processing.service import cancel

router = Router(tags=["jobs"])


@router.get("/v1/jobs", response_model=Items[JobSummaryOutput], response_model_exclude_unset=True, openapi_extra=permission("private.read", "job"))
def list_jobs(ctx: Context = Depends(get_context)):
    rows = ctx.db.scalars(select(Job).where(Job.actor_id == ctx.actor.id)
                         .order_by(Job.created_at.desc()).limit(100))
    return {"items": [serialize(row, ["id", "kind", "state", "attempts", "error_code", "revision"])
                      for row in rows]}


@router.post("/v1/jobs/{job_id}/cancel", response_model=JobCancelledOutput, response_model_exclude_unset=True, openapi_extra=permission("private.edit", "job"))
def cancel_job(job_id: str, ctx: Context = Depends(get_context)):
    row = ctx.get(Job, job_id)
    ctx.require("private.edit", row.project_id, audience="private", owner_id=row.actor_id)
    ctx.version(row)
    result = cancel(ctx.db, job_id, ctx.actor, expected_revision=row.revision)
    ctx.audit("job.cancelled", row.project_id, job_id)
    return {"id": result["id"], "state": result["state"]}

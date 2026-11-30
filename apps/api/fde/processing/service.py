from contextlib import contextmanager
from datetime import timedelta

from fastapi.encoders import jsonable_encoder
from sqlalchemy import and_, or_, select, text, update
from sqlalchemy.dialects.postgresql import insert

from fde.core.config import settings
from fde.core.db import new_id, utcnow
from fde.core.errors import Problem
from fde.processing.models import Job, RuntimeState


def check_generation(db, *, external=False):
    state = db.get(RuntimeState, 1, populate_existing=True)
    if not state or state.generation != settings.deployment_generation:
        raise Problem(409, "deployment_fenced", "当前部署代次已失效")
    if external and (state.recovery_mode or settings.recovery_mode):
        raise Problem(409, "recovery_mode", "恢复期间禁止外发和外部执行")
    return state.generation


def fence_result(db, *, job_id=None, token=None, external=False):
    """Lock policy -> runtime -> job before domain result rows or external writes."""
    from fde.access.service import authorize
    from fde.identity.service import get_actor

    guards = list(db.info.get("guards", []))
    db.info["write"] = True
    for guard in guards:
        guard = dict(guard)
        actor = get_actor(db, guard.pop("actor_id"))
        authorize(db, actor, **guard)
    state = db.scalar(select(RuntimeState).where(RuntimeState.id == 1)
                      .with_for_update(read=True).execution_options(populate_existing=True))
    if not state or state.generation != settings.deployment_generation:
        raise Problem(409, "deployment_fenced", "当前部署代次已失效")
    if external and (state.recovery_mode or settings.recovery_mode):
        raise Problem(409, "recovery_mode", "恢复期间禁止外部写入")
    job = None
    job_id, token = job_id or db.info.get("job_id"), token or db.info.get("job_token")
    if job_id:
        job = db.scalar(select(Job).where(Job.id == job_id)
                        .with_for_update().execution_options(populate_existing=True))
        if (not job or job.state != "leased" or job.lease_token != token
                or job.generation != state.generation or job.lease_until <= utcnow()):
            raise Problem(409, "lease_lost", "作业已取消或租约失效，不能执行外部写入")
    return job


@contextmanager
def storage_effect(db):
    """Hold cancellation/generation fences across a bounded external operation."""
    job = fence_result(db, external=True)
    yield
    # A remote operation may outlast the usual heartbeat interval while its lock
    # prevents another worker from claiming it. Renew before the final commit.
    if job:
        job.lease_until = utcnow() + timedelta(seconds=90)
        db.flush()


def enqueue(db, *, kind, project_id, actor_id, payload, idempotency_key, queue="general",
            max_attempts=5):
    if not 1 <= max_attempts <= 20:
        raise Problem(422, "retry_limit", "重试次数超出限制")
    statement = insert(Job).values(id=new_id(), kind=kind, project_id=project_id,
        actor_id=actor_id, payload=payload, idempotency_key=idempotency_key, queue=queue,
        max_attempts=max_attempts).on_conflict_do_nothing(
            index_elements=[Job.actor_id, Job.kind, Job.idempotency_key])
    db.execute(statement)
    row = db.scalar(select(Job).where(Job.actor_id == actor_id, Job.kind == kind,
                                     Job.idempotency_key == idempotency_key))
    if row.payload != payload or row.project_id != project_id:
        raise Problem(409, "job_key_conflict", "作业幂等键已用于不同输入")
    db.execute(text("SELECT pg_notify('fde_jobs', :queue)"), {"queue": queue})
    return job_dict(row)


def job_dict(row):
    return {key: getattr(row, key) for key in (
        "id", "kind", "project_id", "actor_id", "payload", "state", "queue", "attempts",
        "max_attempts", "lease_token", "lease_until", "generation", "result", "error_code")}


def workflow_status(db, job_id):
    """Metadata only; the owning workflow must authorize its object before calling."""
    row = db.get(Job, job_id, populate_existing=True)
    if not row:
        return None
    return {key: getattr(row, key) for key in
            ("id", "state", "attempts", "max_attempts", "error_code")}


def claim(db, queue="general", lease_seconds=90):
    generation = check_generation(db)
    now = utcnow()
    row = db.scalar(select(Job).where(Job.queue == queue,
        or_(and_(Job.state == "queued", Job.available_at <= now),
            and_(Job.state == "leased", Job.lease_until < now)))
        .order_by(Job.available_at, Job.id).with_for_update(skip_locked=True).limit(1))
    if not row:
        return None
    if row.attempts >= row.max_attempts:
        row.state, row.error_code = "dead", "attempts_exhausted"
        return None
    row.state, row.generation = "leased", generation
    row.attempts += 1
    row.lease_token = new_id()
    row.lease_until = now + timedelta(seconds=lease_seconds)
    db.flush()
    return job_dict(row)


def heartbeat(db, job_id, token, seconds=90):
    check_generation(db)
    result = db.execute(update(Job).where(Job.id == job_id, Job.state == "leased",
        Job.lease_token == token, Job.lease_until > utcnow(),
        Job.generation == settings.deployment_generation)
        .values(lease_until=utcnow() + timedelta(seconds=seconds)))
    return result.rowcount == 1


def complete(db, job_id, token, result):
    fence_result(db, job_id=job_id, token=token)
    updated = db.execute(update(Job).where(Job.id == job_id, Job.state == "leased",
        Job.lease_token == token, Job.lease_until > utcnow(),
        Job.generation == settings.deployment_generation)
        .values(state="succeeded", result=jsonable_encoder(result), lease_until=None,
                revision=Job.revision + 1))
    if updated.rowcount != 1:
        raise Problem(409, "lease_lost", "作业已取消或租约失效，结果不能写入")


def fail(db, job_id, token, code, *, permanent=False):
    row = db.scalar(select(Job).where(Job.id == job_id, Job.lease_token == token,
                    Job.state == "leased").with_for_update())
    if not row:
        return
    row.state = "dead" if permanent or row.attempts >= row.max_attempts else "queued"
    row.error_code = code[:100]
    row.lease_until = None
    row.available_at = utcnow() + timedelta(seconds=min(3600, 2 ** row.attempts))
    row.revision += 1


def cancel(db, job_id, actor, *, expected_revision=None):
    from fde.access.service import authorize

    row = db.get(Job, job_id)
    if not row:
        raise Problem(404, "job_missing", "作业不存在")
    authorize(db, actor, "private.edit", row.project_id, audience="private", owner_id=row.actor_id)
    row = db.scalar(select(Job).where(Job.id == job_id).with_for_update()
                    .execution_options(populate_existing=True))
    if expected_revision is not None and row.revision != expected_revision:
        raise Problem(409, "revision_conflict", "作业已被修改", current_revision=row.revision)
    if row.state in {"queued", "leased"}:
        row.state = "cancelled"
        row.lease_token = None
        row.revision += 1
    return job_dict(row)

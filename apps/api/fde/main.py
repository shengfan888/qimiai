import asyncio
import contextlib
import time
from contextlib import asynccontextmanager
from datetime import datetime, timedelta
from importlib import import_module
from urllib.parse import urlparse

from fastapi import Depends, FastAPI, Request
from fastapi.exceptions import RequestValidationError
from fastapi.responses import JSONResponse, Response
from opentelemetry import trace
from prometheus_client import CONTENT_TYPE_LATEST, Counter, Histogram, generate_latest
from sqlalchemy import BigInteger, and_, case, cast, func, or_, select, text
from sqlalchemy.exc import DBAPIError, IntegrityError
from starlette.exceptions import HTTPException
from starlette.middleware.cors import CORSMiddleware

from fde.assets.models import Asset, AssetVersion
from fde.capture.models import CaptureSession, Gap, Segment, Track
from fde.core.api import (
    Context,
    Router,
    get_context,
    permission,
    public_permission,
    request_body_limit,
)
from fde.core.config import settings
from fde.core.db import SessionLocal, load_models, utcnow
from fde.core.errors import Problem, problem_handler
from fde.core.responses import HealthOutput, OperationsStatusOutput
from fde.execution.models import ExecutionRun, ProviderIdentityLink
from fde.identity.models import Device, DeviceTelemetry, Principal
from fde.model_gateway.models import ModelInvocation
from fde.notifications.listener import listen
from fde.notifications.models import EventLog, Outbox
from fde.processing.models import Job, RuntimeState
from fde.sync.models import ProjectCursor, SyncOperation, SyncRoot

REQUESTS = Counter("fde_http_requests_total", "API requests", ["method", "route", "status"])
LATENCY = Histogram("fde_http_request_seconds", "API latency", ["method", "route"])
tracer = trace.get_tracer("fde.api")


@asynccontextmanager
async def lifespan(app):
    load_models()
    task = asyncio.create_task(listen())
    yield
    task.cancel()
    with contextlib.suppress(asyncio.CancelledError):
        await task


app = FastAPI(title="FDE Workbench", version="0.1.0",
              lifespan=lifespan, docs_url="/docs" if settings.environment != "production" else None,
              redoc_url=None)
app.openapi_version = "3.1.0"
app.add_exception_handler(Problem, problem_handler)
app.add_middleware(CORSMiddleware, allow_origins=[settings.internal_origin, settings.portal_origin],
                   allow_credentials=True, allow_methods=["GET", "POST", "PUT", "PATCH", "DELETE"],
                   allow_headers=["Authorization", "Content-Type", "X-CSRF-Token", "X-FDE-Principal", "If-Match",
                                  "Idempotency-Key", "Last-Event-ID", "Range", "If-Range"],
                   expose_headers=["ETag", "X-Correlation-ID", "Idempotency-Replayed",
                                   "Accept-Ranges", "Content-Range", "Content-Length", "Content-Disposition"])


@app.exception_handler(HTTPException)
async def http_error(request, exc):
    return await problem_handler(request, Problem(exc.status_code, "http_error",
        str(exc.detail), headers=exc.headers))


@app.exception_handler(Exception)
async def unhandled_error(request, exc):
    return await problem_handler(request, Problem(500, "internal_error", "服务暂时无法完成请求"))


@app.exception_handler(RequestValidationError)
async def validation_error(request, exc):
    # Pydantic errors can contain the complete input. Return locations and codes only.
    return JSONResponse(status_code=422, media_type="application/problem+json", content={
        "type": "urn:fde:problem:validation", "status": 422, "code": "validation",
        "detail": "请求字段不符合接口合同", "errors": [
            {"location": list(error["loc"]), "code": error["type"]} for error in exc.errors()],
        "correlation_id": getattr(request.state, "correlation_id", None)})


@app.exception_handler(IntegrityError)
async def integrity_error(request, exc):
    return await problem_handler(request, Problem(409, "constraint_conflict", "对象已存在或关联发生变化"))


@app.exception_handler(DBAPIError)
async def database_error(request, exc):
    code = getattr(exc.orig, "sqlstate", None)
    if code in {"40001", "40P01", "55P03"}:
        return await problem_handler(request, Problem(409, "transaction_conflict", "并发事务冲突，请保留同一幂等键重试"))
    return await problem_handler(request, Problem(503, "database_unavailable", "数据服务暂时不可用"))


@app.middleware("http")
async def boundary(request: Request, call_next):
    if settings.environment == "production":
        portal = request.url.path.startswith("/v1/portal")
        host = request.headers.get("host", "")
        expected = urlparse(settings.portal_api_origin if portal else settings.api_origin).netloc
        auth = request.url.path.startswith("/v1/auth")
        if host != expected and not (auth and host == urlparse(settings.portal_api_origin).netloc):
            return await problem_handler(request, Problem(403, "surface_mismatch", "API 入口不符"))
    size = request.headers.get("content-length")
    if size and (not size.isdigit() or int(size) > request_body_limit(request)):
        return await problem_handler(request, Problem(413, "request_too_large", "请求超出限制"))
    started = time.monotonic()
    with tracer.start_as_current_span(request.method) as span:
        response = await call_next(request)
        route = getattr(request.scope.get("route"), "path", "unmatched")
        span.set_attribute("http.route", route)
        span.set_attribute("http.response.status_code", response.status_code)
    REQUESTS.labels(request.method, route, response.status_code).inc()
    LATENCY.labels(request.method, route).observe(time.monotonic() - started)
    response.headers["X-Content-Type-Options"] = "nosniff"
    response.headers.setdefault("Cache-Control", "no-store")
    if getattr(request.state, "correlation_id", None):
        response.headers["X-Correlation-ID"] = request.state.correlation_id
    response.headers["Referrer-Policy"] = "no-referrer"
    response.headers["Content-Security-Policy"] = (
        "default-src 'none'; script-src 'unsafe-inline' https://cdn.jsdelivr.net; "
        "style-src 'unsafe-inline' https://cdn.jsdelivr.net; connect-src 'self'; "
        "img-src data: https://fastapi.tiangolo.com; frame-ancestors 'none'"
        if request.url.path == "/docs" and settings.environment != "production"
        else "default-src 'none'; frame-ancestors 'none'"
    )
    return response


router = Router()


@router.get("/health/live", response_model=HealthOutput, openapi_extra=public_permission("health.live"))
def live():
    return {"status": "ok"}


@router.get("/health/ready", response_model=HealthOutput, openapi_extra=public_permission("health.ready"))
def ready():
    with SessionLocal() as db:
        db.execute(text("SELECT 1"))
    return {"status": "ready"}


@router.get("/metrics", response_model=None, response_class=Response,
            responses={200: {"description": "Prometheus text exposition.",
                              "content": {"text/plain": {"schema": {"type": "string"}}}}},
            openapi_extra=permission("admin.manage", "metrics"))
def metrics(ctx: Context = Depends(get_context)):
    ctx.require("admin.manage")
    return Response(generate_latest(), media_type=CONTENT_TYPE_LATEST)


@router.get("/v1/admin/status", response_model=OperationsStatusOutput, openapi_extra=permission("admin.manage", "operations"))
def status(ctx: Context = Depends(get_context)):
    ctx.require("admin.manage")
    now = utcnow()
    jobs = dict(ctx.db.execute(select(Job.state, func.count()).group_by(Job.state)).all())
    runtime = ctx.db.get(RuntimeState, 1)
    oldest_pending = ctx.db.scalar(select(func.min(Outbox.created_at)))
    last_event = ctx.db.execute(select(EventLog.created_at, EventLog.envelope["occurred_at"].astext)
        .order_by(EventLog.position.desc()).limit(1)).first()
    dispatch_delay = None
    if last_event and last_event[1]:
        try:
            occurred = datetime.fromisoformat(last_event[1])
            if occurred.tzinfo is not None:
                dispatch_delay = max(0, (last_event.created_at - occurred).total_seconds())
        except ValueError:
            pass
    return {"jobs": jobs, "outbox_pending": ctx.db.scalar(select(func.count()).select_from(Outbox)),
            "last_event_at": last_event.created_at if last_event else None,
            "oldest_queued_at": ctx.db.scalar(select(func.min(Job.created_at)).where(Job.state == "queued")),
            "generation": settings.deployment_generation,
            "recovery_mode": settings.recovery_mode or bool(runtime and runtime.recovery_mode),
            "sampled_at": now, "runtime_generation": runtime.generation if runtime else None,
            "deployment_fenced": not runtime or runtime.generation != settings.deployment_generation,
            "job_queue": {
                "dead_count": jobs.get("dead", 0),
                "expired_lease_count": _operations_count(ctx.db, Job, Job.state == "leased", Job.lease_until < now),
                "retry_wait_count": _operations_count(ctx.db, Job, Job.state == "queued", Job.attempts > 0),
                "oldest_unfinished_at": ctx.db.scalar(select(func.min(Job.created_at)).where(Job.state.in_(["queued", "leased"]))),
            },
            "events": {"oldest_pending_at": oldest_pending,
                "oldest_pending_age_seconds": max(0, (now - oldest_pending).total_seconds()) if oldest_pending else None,
                "last_dispatch_delay_seconds": dispatch_delay},
            "executions": {
                "registered_count": _operations_count(ctx.db, ExecutionRun),
                "waiting_for_person_count": _operations_count(ctx.db, ExecutionRun, ExecutionRun.state == "waiting_for_person"),
                "needs_confirmation_count": _operations_count(ctx.db, ExecutionRun, ExecutionRun.needs_confirmation.is_(True), ExecutionRun.state != "ended"),
                "unknown_count": _operations_count(ctx.db, ExecutionRun, ExecutionRun.state == "unknown"),
                "last_observed_at": ctx.db.scalar(select(func.max(ExecutionRun.last_observed_at))),
            },
            "devices": _device_operations(ctx.db, now),
            "provider_reports": _provider_operations(ctx.db, now),
            "sync": _sync_operations(ctx.db, now),
            "capture": _capture_operations(ctx.db),
            "model_usage": _model_operations(ctx.db, now),
            "storage": _storage_operations(ctx.db, now),
            "client_telemetry": {
                "freshness_seconds": 120, "disk_pressure_status": "unreported", "source_delay_seconds": None,
                "source_delay_status": "unreported", "v42_credits_used": None,
                "v42_usage_status": "unreported",
            }}


def _operations_count(db, model, *conditions):
    return db.scalar(select(func.count()).select_from(model).where(*conditions))


def _device_operations(db, now):
    total = _operations_count(db, Device)
    cutoff = now - timedelta(seconds=120)
    observed_fields = ["received_at", "agent_running", "pending_operations", "sync_conflict_count", "oldest_pending_at",
        "disk_available_bytes", "recording_state", "recording_tracks", "pending_recording_duration_ms"]
    rows = db.execute(select(Device.id, Device.name, Device.revoked, Device.expires_at,
        Device.last_seen_at, Principal.active, *[getattr(DeviceTelemetry, field) for field in observed_fields])
        .outerjoin(Principal, Principal.id == Device.principal_id)
        .outerjoin(DeviceTelemetry, DeviceTelemetry.device_id == Device.id)
        .order_by(Device.created_at.desc(), Device.id.desc()).limit(100)).all()
    reports = select(func.count()).select_from(Device).join(DeviceTelemetry, DeviceTelemetry.device_id == Device.id)
    current_reports = db.scalar(reports.where(DeviceTelemetry.received_at >= cutoff))
    stale_reports = db.scalar(reports.where(DeviceTelemetry.received_at < cutoff))
    online = db.scalar(select(func.count()).select_from(Device).join(Principal, Principal.id == Device.principal_id)
        .join(DeviceTelemetry, DeviceTelemetry.device_id == Device.id).where(Device.revoked.is_(False),
            Device.expires_at > now, Principal.active.is_(True), DeviceTelemetry.received_at >= cutoff))
    return {"registered_count": total,
        "valid_credentials_count": db.scalar(select(func.count()).select_from(Device)
            .join(Principal, Principal.id == Device.principal_id).where(Device.revoked.is_(False),
                Device.expires_at > now, Principal.active.is_(True))),
        "revoked_count": _operations_count(db, Device, Device.revoked.is_(True)),
        "expired_count": _operations_count(db, Device, Device.revoked.is_(False), Device.expires_at <= now),
        "online_count": online, "current_report_count": current_reports, "stale_report_count": stale_reports,
        "unreported_count": total - current_reports - stale_reports,
        "items": [{"id": r.id, "name": r.name, "expires_at": r.expires_at,
            "last_seen_at": r.last_seen_at,
            "online_status": "unreported" if r.received_at is None else "online" if
                r.received_at >= cutoff and not r.revoked and r.expires_at > now and r.active else "offline",
            "report_status": "unreported" if r.received_at is None else "current" if r.received_at >= cutoff else "stale",
            "observation": {field: getattr(r, field) for field in observed_fields} if r.received_at else None,
            "credential_state": "revoked" if r.revoked else "expired" if r.expires_at <= now
                else "identity_inactive" if not r.active else "valid"} for r in rows],
        "has_more": total > len(rows)}


def _provider_operations(db, now):
    cutoff = now - timedelta(hours=24)
    model = ProviderIdentityLink
    supported = model.capabilities.contains(["agent.view.thread.v1"])
    total = _operations_count(db, model)
    rows = db.execute(select(model.id, model.device_id, model.provider, model.cli_version,
        model.verified_at, model.active, model.capabilities)
        .order_by(model.verified_at.desc(), model.id.desc()).limit(100)).all()
    return {"registered_count": total, "freshness_hours": 24,
        "fresh_count": _operations_count(db, model, model.active.is_(True), model.verified_at >= cutoff),
        "stale_count": _operations_count(db, model, model.active.is_(True), model.verified_at < cutoff),
        "inactive_count": _operations_count(db, model, model.active.is_(False)),
        "missing_capability_count": _operations_count(db, model, model.active.is_(True), ~supported),
        "items": [{"id": r.id, "device_id": r.device_id, "provider": r.provider,
            "cli_version": r.cli_version, "reported_at": r.verified_at,
            "report_state": "inactive" if not r.active else "stale" if r.verified_at < cutoff
                else "missing_capability" if "agent.view.thread.v1" not in r.capabilities else "reported",
            "capability_count": len(r.capabilities), "supports_agent_thread": "agent.view.thread.v1" in r.capabilities,
            "assurance": "registered_device_report", "version_matrix_status": "unreported"} for r in rows],
        "has_more": total > len(rows)}


def _sync_operations(db, now):
    total = _operations_count(db, SyncRoot)
    joined = select(func.count()).select_from(SyncRoot).outerjoin(
        ProjectCursor, ProjectCursor.project_id == SyncRoot.project_id)
    rows = db.execute(select(SyncRoot.id, SyncRoot.project_id, SyncRoot.device_id, SyncRoot.status,
        SyncRoot.accepted_cursor, SyncRoot.baseline_ready, SyncRoot.updated_at,
        ProjectCursor.position, ProjectCursor.minimum_cursor).outerjoin(
            ProjectCursor, ProjectCursor.project_id == SyncRoot.project_id)
        .order_by(SyncRoot.updated_at.desc(), SyncRoot.id.desc()).limit(100)).all()
    cutoff = now - timedelta(seconds=120)
    known = DeviceTelemetry.sync_conflict_count.is_not(None)
    current = DeviceTelemetry.received_at >= cutoff
    reports = db.execute(select(func.count(Device.id).label("eligible"),
        func.count(DeviceTelemetry.device_id).filter(known, current).label("current"),
        func.count(DeviceTelemetry.device_id).filter(known, DeviceTelemetry.received_at < cutoff).label("stale"),
        func.sum(DeviceTelemetry.sync_conflict_count).filter(known, current).label("conflicts"),
        func.min(DeviceTelemetry.received_at).filter(known, current).label("oldest"))
        .select_from(Device).join(Principal, Principal.id == Device.principal_id)
        .outerjoin(DeviceTelemetry, DeviceTelemetry.device_id == Device.id)
        .where(Device.revoked.is_(False), Device.expires_at > now, Principal.active.is_(True))).one()
    return {"registered_roots_count": total,
        "active_roots_count": _operations_count(db, SyncRoot, SyncRoot.status == "active"),
        "lagging_roots_count": db.scalar(joined.where(SyncRoot.status == "active", SyncRoot.accepted_cursor < ProjectCursor.position)),
        "baseline_required_count": db.scalar(joined.where(SyncRoot.status == "active", or_(
            SyncRoot.baseline_ready.is_(False), ProjectCursor.id.is_(None), SyncRoot.accepted_cursor < ProjectCursor.minimum_cursor))),
        "operations_without_result_count": _operations_count(db, SyncOperation, SyncOperation.state == "discovered"),
        "oldest_operation_without_result_at": db.scalar(select(func.min(SyncOperation.created_at)).where(SyncOperation.state == "discovered")),
        "conflict_count": int(reports.conflicts) if reports.conflicts is not None else None,
        "conflict_status": "current" if reports.current else "stale" if reports.stale else "unreported",
        "conflict_reported_device_count": reports.current,
        "conflict_stale_device_count": reports.stale,
        "conflict_unreported_device_count": reports.eligible - reports.current - reports.stale,
        "conflict_oldest_report_at": reports.oldest,
        "items": [{"id": r.id, "project_id": r.project_id, "device_id": r.device_id, "state": r.status,
            "accepted_cursor": r.accepted_cursor, "server_cursor": r.position, "minimum_cursor": r.minimum_cursor,
            "baseline_ready": r.baseline_ready, "updated_at": r.updated_at,
            "behind_by": max(0, r.position - r.accepted_cursor) if r.position is not None else None} for r in rows],
        "has_more": total > len(rows)}


def _capture_operations(db):
    unconfirmed = Segment.cloud_confirmed_at.is_(None)
    segments = db.execute(select(func.count(), func.coalesce(func.sum(Segment.size), 0),
        func.coalesce(func.sum(Segment.end_ns - Segment.start_ns), 0), func.min(Segment.created_at))
        .where(unconfirmed)).one()
    return {"registered_sessions_count": _operations_count(db, CaptureSession),
        "sessions_reported_active_count": _operations_count(db, CaptureSession, CaptureSession.state == "active"),
        "registered_tracks_count": _operations_count(db, Track),
        "tracks_reported_recording_count": _operations_count(db, Track, Track.state == "recording"),
        "reported_gaps_count": _operations_count(db, Gap),
        "reported_gap_track_milliseconds": int(db.scalar(select(func.coalesce(func.sum(Gap.end_ns - Gap.start_ns), 0))) // 1_000_000),
        "unconfirmed_registered_segments_count": segments[0],
        "unconfirmed_registered_bytes": int(segments[1]),
        "unconfirmed_registered_track_milliseconds": int(segments[2]) // 1_000_000,
        "corrupt_registered_segments_count": _operations_count(db, Segment, Segment.state == "corrupt"),
        "oldest_unconfirmed_registered_at": segments[3],
        "last_registration_at": db.scalar(select(func.max(Segment.created_at)))}


def _model_operations(db, now):
    day = now.replace(hour=0, minute=0, second=0, microsecond=0)
    counts = dict(db.execute(select(ModelInvocation.state, func.count())
        .where(ModelInvocation.created_at >= day).group_by(ModelInvocation.state)).all())
    result = {"window_start": day, "invocation_count": sum(counts.values()),
        **{f"{state}_count": counts.get(state, 0) for state in ["sent", "succeeded", "unknown", "reconciled"]}}
    for field, key in [("prompt", "prompt_tokens"), ("completion", "completion_tokens"), ("total", "total_tokens")]:
        value = ModelInvocation.usage[key].astext
        valid = and_(func.jsonb_typeof(ModelInvocation.usage[key]) == "number", value.op("~")("^[0-9]{1,18}$"))
        reported, tokens = db.execute(select(func.count().filter(valid),
            func.sum(cast(case((valid, value), else_=None), BigInteger)))
            .where(ModelInvocation.created_at >= day)).one()
        result[field] = {"tokens": int(tokens) if tokens is not None else None, "reported_invocations": reported}
    return result


def _storage_operations(db, now):
    versions = db.execute(select(func.count(), func.coalesce(func.sum(AssetVersion.size), 0),
        func.count().filter(AssetVersion.created_at >= now - timedelta(hours=24)),
        func.coalesce(func.sum(AssetVersion.size).filter(AssetVersion.created_at >= now - timedelta(hours=24)), 0))).one()
    # Restoration can create several immutable versions pointing to one blob.
    blobs = select(AssetVersion.storage_key, func.max(AssetVersion.size).label("size"))\
        .join(Asset, Asset.id == AssetVersion.asset_id).where(Asset.erasure_state != "purged")\
        .group_by(AssetVersion.storage_key).subquery()
    retained = db.execute(select(func.count(), func.coalesce(func.sum(blobs.c.size), 0)).select_from(blobs)).one()
    return {"registered_assets_count": _operations_count(db, Asset), "registered_versions_count": versions[0],
        "registered_version_bytes": int(versions[1]), "retained_unique_blob_count": retained[0],
        "retained_unique_blob_bytes": int(retained[1]), "versions_created_24h_count": versions[2],
        "version_bytes_created_24h": int(versions[3]), "measurement": "database_metadata",
        "physical_storage_bytes": None, "physical_storage_status": "unreported"}


app.include_router(router)
app.include_router(import_module("fde.core.export").router)
for module in ("identity", "projects", "requirements", "delivery", "conversations", "assets",
               "sync", "capture", "inbox", "ingestion", "search", "processing", "notifications",
               "execution", "model_gateway", "plugins", "materials", "personas", "radar"):
    app.include_router(import_module(f"fde.{module}.routes").router)
app.include_router(import_module("fde.projects.brief_routes").router)

_original_openapi = app.openapi


def contract_openapi():
    from fde.core.openapi import enrich_schema
    return enrich_schema(_original_openapi())


app.openapi = contract_openapi

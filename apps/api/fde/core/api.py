import hashlib
import json
import re
from dataclasses import dataclass
from datetime import timedelta

from cryptography.fernet import Fernet
from fastapi import APIRouter, Request
from fastapi.encoders import jsonable_encoder
from fastapi.responses import JSONResponse
from fastapi.routing import APIRoute
from pydantic import BaseModel, ConfigDict
from sqlalchemy import inspect, select, text

from fde.access.service import authorize
from fde.access.service import revision as policy_revision
from fde.audit.service import record
from fde.core.config import settings
from fde.core.db import SessionLocal, new_id, utcnow
from fde.core.errors import Problem
from fde.identity.models import IdempotencyRecord
from fde.identity.service import Actor, get_actor, require_admin_unlocked, resolve_actor
from fde.notifications.service import emit

AGENT_SNAPSHOT_MAX_BYTES = 8 * 1024 * 1024


def request_body_limit(request):
    if (request.method == "PUT" and re.fullmatch(
            r"/v1/agent-sessions/[0-9a-fA-F-]{36}/snapshot", request.url.path)):
        return AGENT_SNAPSHOT_MAX_BYTES
    return settings.max_request_bytes


class Schema(BaseModel):
    model_config = ConfigDict(extra="forbid")


def permission(action, resource):
    return {"x-permission": {"action": action, "resource": resource}}


def public_permission(action, *, idempotent=False):
    return {"x-permission": {"action": action, "resource": "public"},
            "x-public": True, "x-no-idempotency": not idempotent}


def serialize(row, fields=None):
    fields = fields or [attr.key for attr in inspect(row).mapper.column_attrs]
    return jsonable_encoder({field: getattr(row, field) for field in fields})


@dataclass
class Context:
    db: object
    actor: Actor | None
    request: Request

    def require(self, action, project_id=None, **kwargs):
        if action == "admin.manage":
            require_admin_unlocked(self.db, self.actor)
        authorize(self.db, self.actor, action, project_id, **kwargs)

    def get(self, model, id, lock=False):
        query = select(model).where(model.id == id)
        if lock:
            query = query.with_for_update()
        row = self.db.scalar(query.execution_options(populate_existing=lock))
        if row is None:
            raise Problem(404, "not_found", "对象不存在或不可访问")
        return row

    def version(self, row):
        supplied = self.request.headers.get("if-match")
        if supplied is None:
            raise Problem(428, "revision_required", "修改必须提供 If-Match 修订号")
        if supplied.strip('"') != str(row.revision):
            raise Problem(409, "revision_conflict", "对象已被修改，请刷新后重试",
                          current_revision=row.revision)

    def emit(self, type, project_id, object_id, revision, **kwargs):
        emit(self.db, self.actor, type, project_id, object_id, revision, **kwargs)

    def audit(self, action, project_id, object_id, details=None):
        record(self.db, self.actor, action, project_id, object_id, details)


def get_context(request: Request) -> Context:
    return request.state.context


class AuthorizedRoute(APIRoute):
    def get_route_handler(self):
        original = super().get_route_handler()
        metadata = self.openapi_extra or {}

        async def handle(request: Request):
            if "x-permission" not in metadata:
                raise RuntimeError(f"Missing permission declaration: {self.path}")
            request.state.correlation_id = new_id()
            write = request.method not in {"GET", "HEAD", "OPTIONS"}
            chunks = bytearray()
            max_bytes = request_body_limit(request)
            async for chunk in request.stream():
                chunks.extend(chunk)
                if len(chunks) > max_bytes:
                    raise Problem(413, "request_too_large", "请求过大，请使用分片上传")
            body = bytes(chunks)
            request._body = body
            with SessionLocal() as db:
                db.info.update(write=write, correlation_id=request.state.correlation_id)
                actor = None if metadata.get("x-public") else resolve_actor(request, db)
                if actor:
                    expected_principal = request.headers.get("x-fde-principal")
                    if expected_principal and expected_principal != actor.id:
                        raise Problem(409, "identity_changed", "账号已变化，请重新核验身份后再操作")
                    device_param = metadata.get("x-device-id-param")
                    if metadata.get("x-device-only") and not actor.device_id:
                        raise Problem(403, "device_required", "此接口仅允许已登记设备访问")
                    if metadata.get("x-browser-only") and (actor.device_id or not actor.session_id):
                        raise Problem(403, "browser_session_required", "此操作需要本人在已登录界面确认")
                    if device_param and (
                        not actor.device_id
                        or actor.device_id != request.path_params.get(device_param)
                    ):
                        raise Problem(403, "device_required", "此接口仅允许对应登记设备访问")
                    portal = self.path.startswith("/v1/portal")
                    auth_route = self.path.startswith("/v1/auth")
                    if actor.kind == "customer" and not (portal or auth_route):
                        raise Problem(403, "internal_only", "客户只能使用客户门户接口")
                    origin = request.headers.get("origin")
                    expected = settings.portal_origin if portal else settings.internal_origin
                    if origin and origin != expected and not auth_route:
                        raise Problem(403, "origin_denied", "入口来源不符")
                request.state.context = Context(db, actor, request)
                # Step-up applies before cached responses as well as fresh execution.
                if (metadata["x-permission"]["action"] == "admin.manage"
                        or self.path == "/v1/admin" or self.path.startswith("/v1/admin/")):
                    if actor is None:
                        raise Problem(401, "authentication_required", "请先登录")
                    require_admin_unlocked(db, actor)
                scope = request_hash = None
                if write and not metadata.get("x-no-idempotency"):
                    key = request.headers.get("idempotency-key", "")
                    if not 8 <= len(key) <= 200:
                        raise Problem(400, "idempotency_required", "请提供 8–200 字符的 Idempotency-Key")
                    actor_key = actor.id if actor else "public"
                    if metadata.get("x-device-only"):
                        actor_key += ":" + actor.device_id
                    scope = hashlib.sha256(f"{actor_key}:{request.method}:{request.url.path}:{key}".encode()).hexdigest()
                    request_hash = hashlib.sha256(body + str(request.url.query).encode()
                                                  + request.headers.get("if-match", "").encode()).hexdigest()
                    lock = int(scope[:16], 16) - (1 << 63)
                    db.execute(text("SELECT pg_advisory_xact_lock(:lock)"), {"lock": lock})
                    prior = db.get(IdempotencyRecord, scope)
                    if prior and prior.expires_at > utcnow():
                        if prior.request_hash != request_hash:
                            raise Problem(409, "idempotency_mismatch", "相同幂等键不能用于不同请求")
                        if prior.invalidated:
                            raise Problem(410, "idempotency_source_invalidated", "来源已失效，缓存内容已撤除；请求不会再次执行")
                        for guard in prior.guards:
                            guard = dict(guard)
                            if guard["action"] == "admin.manage":
                                require_admin_unlocked(db, actor)
                            guard_actor = get_actor(db, guard.pop("actor_id"))
                            authorize(db, guard_actor, **guard)
                        if any(policy_revision(db, project_id) != value
                               for project_id, value in prior.policy_revisions.items()):
                            raise Problem(409, "idempotency_policy_changed", "权限或受众已变更，请重新获取当前结果")
                        from fde.assets.service import get_version, portal_version
                        for version_id in prior.asset_version_guards:
                            get_version(db, actor, version_id)
                        for version_id in prior.portal_version_guards:
                            portal_version(db, actor, version_id)
                        from fde.conversations.service import validate_cached_message
                        for message_id, guard in prior.message_guards.items():
                            validate_cached_message(db, actor, message_id, **guard)
                        cached = json.loads(Fernet(settings.response_encryption_key.encode()).decrypt(prior.encrypted_body))
                        return JSONResponse(cached, status_code=prior.status,
                                            headers={**prior.response_headers, "Idempotency-Replayed": "true",
                                                     "X-Correlation-ID": request.state.correlation_id,
                                                     "Cache-Control": "no-store"})
                    if prior:
                        db.delete(prior)
                        db.flush()
                    db.info["idempotency_key"] = key
                try:
                    response = await original(request)
                    if response.status_code >= 400:
                        db.rollback()
                        return response
                    if scope:
                        from fde.assets.service import lock_cached_version
                        for version_id in sorted(db.info.get("asset_version_guards", [])):
                            lock_cached_version(db, actor, version_id)
                        for version_id in sorted(db.info.get("portal_version_guards", [])):
                            lock_cached_version(db, actor, version_id, portal=True)
                        content_type = response.headers.get("content-type", "")
                        if "json" not in content_type:
                            raise RuntimeError("Mutations must return JSON for safe idempotency")
                        db.add(IdempotencyRecord(scope=scope, request_hash=request_hash,
                            status=response.status_code,
                            encrypted_body=Fernet(settings.response_encryption_key.encode()).encrypt(response.body),
                            guards=db.info.get("guards", []),
                            policy_revisions={guard["project_id"]: policy_revision(db, guard["project_id"])
                                for guard in db.info.get("guards", []) if guard["project_id"]},
                            asset_version_guards=sorted(db.info.get("asset_version_guards", [])),
                            portal_version_guards=sorted(db.info.get("portal_version_guards", [])),
                            message_guards=db.info.get("message_guards", {}),
                            response_headers={k: v for k, v in response.headers.items()
                                              if k.lower() in {"etag", "location"}},
                            expires_at=utcnow() + timedelta(hours=48)))
                    db.commit()
                    response.headers["X-Correlation-ID"] = request.state.correlation_id
                    response.headers["Cache-Control"] = "no-store"
                    return response
                except BaseException:
                    db.rollback()
                    raise
        return handle


class Router(APIRouter):
    def __init__(self, *args, **kwargs):
        kwargs.setdefault("route_class", AuthorizedRoute)
        super().__init__(*args, **kwargs)

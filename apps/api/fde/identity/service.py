import hashlib
import secrets
from dataclasses import dataclass
from datetime import timedelta

from fastapi import Request
from sqlalchemy import delete, or_, select, update

from fde.core.config import settings
from fde.core.db import utcnow
from fde.core.errors import Problem
from fde.identity.models import Device, Principal, Session


def invalidate_asset_responses(db, version_ids):
    """Remove cached bodies, preserving request keys so erasure cannot replay writes."""
    from fde.identity.models import IdempotencyRecord

    if not version_ids:
        return
    dependencies = []
    for version_id in version_ids:
        dependencies.extend([IdempotencyRecord.asset_version_guards.contains([version_id]),
                             IdempotencyRecord.portal_version_guards.contains([version_id])])
    db.execute(update(IdempotencyRecord).where(or_(*dependencies)).values(
        encrypted_body=b"", invalidated=True))


def invalidate_message_responses(db, message_ids):
    from fde.identity.models import IdempotencyRecord

    if message_ids:
        db.execute(update(IdempotencyRecord).where(or_(
            *(IdempotencyRecord.message_guards.op("?")(message_id) for message_id in message_ids)
        )).values(encrypted_body=b"", invalidated=True))


def prune_ephemeral(db):
    """Only expired protocol state; principal/device/business history is retained."""
    from fde.identity.models import Handoff, IdempotencyRecord, LoginState, NativeLoginGrant

    result = {}
    for model in (Handoff, IdempotencyRecord, LoginState, NativeLoginGrant, Session):
        result[model.__tablename__] = db.execute(delete(model).where(
            model.expires_at < utcnow())).rowcount
    return result


@dataclass(frozen=True)
class Actor:
    id: str
    kind: str
    is_admin: bool = False
    device_id: str | None = None
    session_id: str | None = None


def digest(value: str) -> str:
    return hashlib.sha256(value.encode()).hexdigest()


def get_actor(db, principal_id: str) -> Actor:
    principal = db.get(Principal, principal_id, populate_existing=True)
    if not principal or not principal.active:
        raise Problem(401, "identity_inactive", "身份不可用或已撤销")
    return Actor(principal.id, principal.kind, principal.is_admin)


def require_admin_session(db, actor, *, exclusive=False):
    """Administrative authority is bound to a current internal browser session."""
    current = get_actor(db, actor.id)
    if current.kind != "internal" or not current.is_admin:
        raise Problem(403, "admin_required", "需要管理员权限")
    if actor.device_id or not actor.session_id:
        raise Problem(403, "admin_reauthentication_required", "请在浏览器中重新验证管理员身份")
    session = db.scalar(select(Session).where(Session.id == actor.session_id)
                        .with_for_update(read=not exclusive)
                        .execution_options(populate_existing=True))
    if (not session or session.principal_id != current.id or session.surface != "internal"
            or session.revoked or session.expires_at <= utcnow()):
        raise Problem(401, "session_invalid", "登录已过期或已撤销")
    return session


def require_admin_unlocked(db, actor):
    session = require_admin_session(db, actor)
    if not session.admin_unlocked_until or session.admin_unlocked_until <= utcnow():
        raise Problem(403, "admin_reauthentication_required", "管理区已锁定，请重新验证管理员身份")
    return session


def admin_status(db, actor):
    current = get_actor(db, actor.id)
    is_admin = current.kind == "internal" and current.is_admin
    expires_at = None
    if is_admin and actor.session_id and not actor.device_id:
        session = require_admin_session(db, actor)
        if session.admin_unlocked_until and session.admin_unlocked_until > utcnow():
            expires_at = min(session.admin_unlocked_until, session.expires_at)
    return {"is_admin": is_admin, "unlocked": expires_at is not None, "expires_at": expires_at}


def principal_summary(db, principal_id: str) -> dict:
    principal = db.get(Principal, principal_id)
    if not principal or not principal.active:
        raise Problem(404, "principal_not_found", "成员不存在")
    return {key: getattr(principal, key) for key in ("id", "kind", "display_name", "email")}


def principal_options(db, *, allowed_ids, include_internal=False, kind=None, q=None,
                      after=None, limit=50):
    """Safe directory values; the caller supplies an already-authorized project scope."""
    scope = Principal.id.in_(allowed_ids)
    if include_internal:
        scope = or_(scope, Principal.kind == "internal")
    query = select(Principal).where(Principal.active.is_(True), scope)
    if kind:
        query = query.where(Principal.kind == kind)
    if q:
        query = query.where(Principal.display_name.icontains(q, autoescape=True))
    if after:
        query = query.where(Principal.id > after)
    rows = db.scalars(query.order_by(Principal.id).limit(limit + 1)).all()
    return {"items": [{key: getattr(row, key) for key in ("id", "kind", "display_name")}
                      for row in rows[:limit]],
            "next_cursor": rows[limit - 1].id if len(rows) > limit else None}


def resolve_actor(request: Request, db) -> Actor:
    authorization = request.headers.get("Authorization", "")
    if authorization.startswith("Bearer "):
        device = db.scalar(select(Device).where(
            Device.token_hash == digest(authorization[7:]), Device.revoked.is_(False),
            Device.expires_at > utcnow()))
        if not device:
            raise Problem(401, "device_invalid", "设备凭据无效或已撤销")
        actor = get_actor(db, device.principal_id)
        if actor.kind != "internal":
            raise Problem(403, "device_internal_only", "普通客户不开放设备能力")
        return Actor(actor.id, actor.kind, actor.is_admin, device_id=device.id)
    surface = "portal" if request.url.path.startswith("/v1/portal") else "internal"
    # Auth routes use explicit surface to bind the session cookie to its origin.
    if request.url.path.startswith("/v1/auth"):
        surface = request.query_params.get("surface", "internal")
    token = request.cookies.get(f"fde_{surface}")
    if not token:
        raise Problem(401, "authentication_required", "请先登录")
    session = db.scalar(select(Session).where(
        Session.token_hash == digest(token), Session.revoked.is_(False),
        Session.expires_at > utcnow(), Session.surface == surface))
    if not session:
        raise Problem(401, "session_invalid", "登录已过期或已撤销")
    actor = get_actor(db, session.principal_id)
    expected_origin = settings.portal_origin if surface == "portal" else settings.internal_origin
    origin = request.headers.get("origin")
    if origin and origin != expected_origin:
        raise Problem(403, "origin_denied", "请求来源与当前入口不符")
    if request.method not in {"GET", "HEAD", "OPTIONS"}:
        if origin != expected_origin or not secrets.compare_digest(
                digest(request.headers.get("x-csrf-token", "")), session.csrf_hash):
            raise Problem(403, "csrf_invalid", "请求校验失败")
    return Actor(actor.id, actor.kind, actor.is_admin, session_id=session.id)


def create_session(db, principal_id: str, surface: str):
    token, csrf = secrets.token_urlsafe(40), secrets.token_urlsafe(32)
    session = Session(principal_id=principal_id, token_hash=digest(token),
                      csrf_hash=digest(csrf), surface=surface,
                      expires_at=utcnow() + timedelta(hours=settings.session_hours))
    db.add(session)
    db.flush()
    return session, token, csrf


def create_device(db, principal_id: str, name: str):
    token = secrets.token_urlsafe(48)
    device = Device(principal_id=principal_id, name=name, token_hash=digest(token),
                    expires_at=utcnow() + timedelta(days=30))
    db.add(device)
    db.flush()
    return device, token


def validate_device(db, actor, device_id):
    device = db.get(Device, device_id, populate_existing=True)
    if (not device or device.principal_id != actor.id or device.revoked
            or device.expires_at <= utcnow()):
        raise Problem(403, "device_unavailable", "设备不属于当前成员或已撤销")
    return {"id": device.id, "owner_id": device.principal_id, "name": device.name}


def verified_email(db, principal_id, *, lock=False):
    """Current verified identity address; callers never supply a delivery address."""
    query = select(Principal).where(Principal.id == principal_id)
    if lock:
        query = query.with_for_update(read=True)
    principal = db.scalar(query.execution_options(populate_existing=True))
    if not principal or not principal.active:
        raise Problem(401, "identity_inactive", "身份不可用或已撤销")
    if not principal.email_verified:
        raise Problem(403, "email_not_verified", "身份邮箱尚未验证")
    if not principal.email or any(char in principal.email for char in "\r\n\x00"):
        raise Problem(422, "invalid_identity_email", "身份邮箱无效")
    return {"id": principal.id, "kind": principal.kind, "email": principal.email}

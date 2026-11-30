import base64
import hashlib
import secrets
from datetime import timedelta
from functools import lru_cache
from typing import Literal
from urllib.parse import urlencode

import httpx
import jwt
from fastapi import Depends, Query, Request
from fastapi.responses import JSONResponse, RedirectResponse
from pydantic import AwareDatetime, Field
from sqlalchemy import delete, select

from fde.core.api import (
    Context,
    Router,
    Schema,
    get_context,
    permission,
    public_permission,
    serialize,
)
from fde.core.config import settings
from fde.core.db import utcnow
from fde.core.errors import Problem
from fde.core.responses import Items
from fde.identity.models import (
    Device,
    DeviceTelemetry,
    Handoff,
    Invitation,
    LoginState,
    NativeLoginGrant,
    Principal,
    Session,
)
from fde.identity.responses import (
    AdminLockOutput,
    AdminStatusOutput,
    CsrfOutput,
    CurrentPrincipalOutput,
    DeviceOutput,
    DeviceRegistrationOutput,
    DeviceRevocationOutput,
    DeviceTelemetryCursorOutput,
    DeviceTelemetryReceiptOutput,
    HandoffOutput,
    InvitationAcceptedOutput,
    InvitationOutput,
    LogoutOutput,
    NativeLoginExchangeOutput,
)
from fde.identity.service import (
    Actor,
    admin_status,
    create_device,
    create_session,
    digest,
    principal_summary,
    require_admin_session,
    validate_device,
)

router = Router(tags=["identity"])


def challenge(verifier):
    return base64.urlsafe_b64encode(hashlib.sha256(verifier.encode()).digest()).decode().rstrip("=")


def backchannel(url):
    if settings.oidc_backchannel_issuer and url.startswith(settings.oidc_issuer.rstrip("/") + "/"):
        return settings.oidc_backchannel_issuer.rstrip("/") + url[len(settings.oidc_issuer.rstrip("/")):]
    return url


@lru_cache(maxsize=1)
def discovery():
    try:
        response = httpx.get(backchannel(settings.oidc_issuer.rstrip("/") + "/.well-known/openid-configuration"),
                             timeout=10)
        response.raise_for_status()
        data = response.json()
        if data["issuer"] != settings.oidc_issuer:
            raise ValueError("issuer mismatch")
        if settings.environment == "production" and not all(data[key].startswith("https://")
                for key in ("authorization_endpoint", "token_endpoint", "jwks_uri")):
            raise ValueError("insecure OIDC endpoint")
        return data
    except (httpx.HTTPError, ValueError, KeyError):
        raise Problem(503, "identity_provider_unavailable", "身份服务暂时不可用") from None


def set_session_cookie(response, token, surface):
    response.set_cookie(f"fde_{surface}", token, httponly=True, secure=settings.cookie_secure,
                        samesite="lax", max_age=settings.session_hours * 3600, path="/")


def start_login(ctx, surface, *, admin_session=None, native=None):
    metadata = discovery()
    state, browser, nonce, verifier = (secrets.token_urlsafe(40) for _ in range(4))
    if admin_session:
        # A new attempt supersedes earlier attempts, including an in-flight callback.
        ctx.db.execute(delete(LoginState).where(LoginState.reauth_session_id == admin_session.id))
        admin_session.admin_reauth_state_hash = digest(state)
    ctx.db.add(LoginState(state_hash=digest(state), browser_hash=digest(browser), nonce=nonce,
                         verifier=verifier, surface=surface,
                         purpose="admin" if admin_session else "native" if native else "login",
                         reauth_session_id=admin_session.id if admin_session else None,
                         reauth_principal_id=ctx.actor.id if admin_session else None,
                         native_state=native["state"] if native else None,
                         native_challenge=native["challenge"] if native else None,
                         native_device_name=native["device_name"] if native else None,
                         expires_at=utcnow() + timedelta(minutes=10)))
    origin = settings.portal_api_origin if surface == "portal" else settings.api_origin
    params = {"response_type": "code", "client_id": settings.oidc_client_id,
              "redirect_uri": origin + "/v1/auth/callback", "scope": "openid email profile",
              "state": state, "nonce": nonce, "code_challenge": challenge(verifier),
              "code_challenge_method": "S256"}
    if settings.oidc_require_mfa:
        params["acr_values"] = "2"
    if admin_session:
        params.update(prompt="login", max_age=0)
    response = RedirectResponse(metadata["authorization_endpoint"] + "?" + urlencode(params), 302)
    response.set_cookie("fde_oidc", browser, httponly=True, secure=settings.cookie_secure,
                        samesite="lax", max_age=600, path="/v1/auth")
    return response


@router.get("/v1/auth/login", response_model=None, status_code=302, response_class=RedirectResponse, openapi_extra=public_permission("auth.login"))
def login(surface: Literal["internal", "portal"] = "internal", ctx: Context = Depends(get_context)):
    return start_login(ctx, surface)


@router.get("/v1/auth/native/start", response_model=None, status_code=302,
            response_class=RedirectResponse, openapi_extra=public_permission("auth.native_start"))
def native_login_start(request: Request,
                       state: str = Query(min_length=32, max_length=128),
                       pkce_challenge: str = Query(alias="challenge", pattern=r"^[A-Za-z0-9_-]{43}$"),
                       device_name: str = Query(min_length=1, max_length=100),
                       ctx: Context = Depends(get_context)):
    """Start internal OIDC; the app return URI is fixed and cannot be supplied by callers."""
    if set(request.query_params) - {"state", "challenge", "device_name"}:
        raise Problem(422, "native_login_parameters", "原生登录只接受 state、challenge 和 device_name")
    return start_login(ctx, "internal", native={"state": state, "challenge": pkce_challenge,
                                                "device_name": device_name})


class NativeLoginExchange(Schema):
    code: str = Field(min_length=1, max_length=200)
    verifier: str = Field(min_length=43, max_length=128, pattern=r"^[A-Za-z0-9._~-]+$")


@router.post("/v1/auth/native/exchange", response_model=NativeLoginExchangeOutput,
             openapi_extra=public_permission("auth.native_exchange"))
def exchange_native_login(data: NativeLoginExchange, ctx: Context = Depends(get_context)):
    """A successful grant is consumed once, without caching its device credential."""
    grant = ctx.db.scalar(select(NativeLoginGrant).where(
        NativeLoginGrant.code_hash == digest(data.code)).with_for_update()
        .execution_options(populate_existing=True))
    if (not grant or grant.consumed or grant.expires_at <= utcnow()
            or not secrets.compare_digest(grant.challenge, challenge(data.verifier))):
        raise Problem(401, "native_login_invalid", "原生登录交接已过期、已使用或校验失败")
    principal = ctx.db.scalar(select(Principal).where(Principal.id == grant.principal_id)
        .with_for_update(read=True).execution_options(populate_existing=True))
    if not principal or not principal.active or principal.kind != "internal":
        raise Problem(403, "internal_identity_required", "此入口需要有效的内部团队身份")
    grant.consumed = True
    ctx.actor = Actor(principal.id, principal.kind, principal.is_admin)
    device, token = create_device(ctx.db, principal.id, grant.device_name)
    ctx.audit("device.registered", None, device.id, {"login_flow": "native"})
    return {"account_id": principal.id, "device_id": device.id,
            "token": token, "expires_at": device.expires_at}


@router.get("/v1/auth/admin/status", response_model=AdminStatusOutput, openapi_extra=permission("private.read", "session"))
def admin_gate_status(ctx: Context = Depends(get_context)):
    return admin_status(ctx.db, ctx.actor)


@router.get("/v1/auth/admin/unlock", response_model=None, status_code=302, response_class=RedirectResponse, openapi_extra=permission("private.read", "session"))
def admin_unlock(ctx: Context = Depends(get_context)):
    session = require_admin_session(ctx.db, ctx.actor, exclusive=True)
    return start_login(ctx, "internal", admin_session=session)


@router.post("/v1/auth/admin/lock", response_model=AdminLockOutput, openapi_extra={**permission("private.edit", "session"), "x-no-idempotency": True})
def admin_lock(ctx: Context = Depends(get_context)):
    session = require_admin_session(ctx.db, ctx.actor, exclusive=True)
    session.admin_unlocked_until = None
    session.admin_reauth_state_hash = None
    ctx.db.execute(delete(LoginState).where(LoginState.reauth_session_id == session.id))
    ctx.audit("identity.admin_locked", None, session.id)
    return {"locked": True}


def complete_admin_reauthentication(ctx, request, login_state, claims):
    actor = Actor(login_state.reauth_principal_id, "internal",
                  session_id=login_state.reauth_session_id)
    session = require_admin_session(ctx.db, actor, exclusive=True)
    # Possession of the callback cookie alone cannot unlock another browser session.
    if (not secrets.compare_digest(session.token_hash,
                                   digest(request.cookies.get("fde_internal", "")))
            or session.admin_reauth_state_hash != login_state.state_hash):
        raise Problem(403, "admin_reauthentication_invalid", "管理员验证会话已变化，请重新解锁")
    principal = ctx.db.get(Principal, actor.id, populate_existing=True)
    if principal.issuer != claims["iss"] or principal.subject != claims["sub"]:
        raise Problem(403, "admin_identity_changed", "重新验证必须使用当前管理员账号")
    session.admin_reauth_state_hash = None
    session.admin_unlocked_until = min(session.expires_at, utcnow() + timedelta(minutes=15))
    ctx.actor = actor
    ctx.audit("identity.admin_unlocked", None, session.id)
    response = RedirectResponse(settings.internal_origin + "/#/management", 302)
    response.delete_cookie("fde_oidc", path="/v1/auth")
    return response


@router.get("/v1/auth/callback", response_model=None, status_code=302, response_class=RedirectResponse, openapi_extra=public_permission("auth.callback"))
def callback(request: Request, code: str = "", state: str = "", ctx: Context = Depends(get_context)):
    login_state = ctx.db.scalar(select(LoginState).where(LoginState.state_hash == digest(state),
                       LoginState.expires_at > utcnow()).with_for_update())
    if not login_state or not secrets.compare_digest(login_state.browser_hash,
                                                       digest(request.cookies.get("fde_oidc", ""))):
        raise Problem(400, "oauth_state_invalid", "登录状态无效或已过期")
    admin_reauth = login_state.purpose == "admin"
    if admin_reauth:
        # Commit consumption before external I/O: failures and outer rollback must
        # never make an administrator callback reusable. No grant exists yet.
        ctx.db.delete(login_state)
        ctx.db.commit()
    metadata = discovery()
    origin = settings.portal_api_origin if login_state.surface == "portal" else settings.api_origin
    try:
        token_response = httpx.post(backchannel(metadata["token_endpoint"]), data={
            "grant_type": "authorization_code", "code": code, "client_id": settings.oidc_client_id,
            "client_secret": settings.oidc_client_secret, "code_verifier": login_state.verifier,
            "redirect_uri": origin + "/v1/auth/callback"}, timeout=15)
        token_response.raise_for_status()
        token = token_response.json()["id_token"]
        key = jwt.PyJWKClient(backchannel(metadata["jwks_uri"]), timeout=10).get_signing_key_from_jwt(token)
        claims = jwt.decode(token, key.key, algorithms=["RS256", "ES256"],
            audience=settings.oidc_client_id, issuer=settings.oidc_issuer,
            options={"require": ["exp", "iat", "sub", "iss", "aud", "nonce"]})
        if claims["nonce"] != login_state.nonce or claims.get("email_verified") is not True:
            raise ValueError("unverified identity")
        if claims.get("azp", settings.oidc_client_id) != settings.oidc_client_id:
            raise ValueError("invalid authorized party")
    except (httpx.HTTPError, jwt.PyJWTError, ValueError, KeyError):
        raise Problem(401, "oidc_validation_failed", "身份验证失败，请重新登录") from None
    if admin_reauth:
        auth_time = claims.get("auth_time")
        if (type(auth_time) is not int
                or auth_time < int(login_state.created_at.timestamp())
                or auth_time > int(utcnow().timestamp())):
            raise Problem(401, "admin_reauthentication_stale", "身份服务未确认本次重新验证，请重新输入管理员密码")
    groups = claims.get("groups", [])
    internal = settings.oidc_internal_group in groups
    if login_state.surface == "internal" and not internal:
        raise Problem(403, "internal_identity_required", "此入口需要内部团队身份")
    if login_state.surface == "portal" and internal:
        raise Problem(403, "customer_identity_required", "客户确认应使用独立客户身份")
    if internal and settings.oidc_require_mfa and not (
            str(claims.get("acr")) in {"2", "3"} or
            set(claims.get("amr", [])) & {"mfa", "otp", "hwk"}):
        raise Problem(403, "mfa_required", "内部登录必须完成多因素验证")
    if admin_reauth:
        return complete_admin_reauthentication(ctx, request, login_state, claims)
    principal = ctx.db.scalar(select(Principal).where(Principal.issuer == claims["iss"],
                                                      Principal.subject == claims["sub"]))
    kind = "internal" if internal else "customer"
    if not principal:
        principal = Principal(issuer=claims["iss"], subject=claims["sub"], email=claims["email"],
            display_name=claims.get("name", claims["email"])[:200], kind=kind)
        ctx.db.add(principal)
        ctx.db.flush()
    elif not principal.active or principal.kind != kind:
        raise Problem(403, "identity_changed", "身份类型变化或已停用，请联系管理员")
    # issuer+subject is authoritative; never merge two principals using their email.
    principal.email = claims["email"]
    principal.email_verified = True
    if login_state.purpose == "native":
        return complete_native_login(ctx, login_state, principal)
    session, session_token, _ = create_session(ctx.db, principal.id, login_state.surface)
    response = RedirectResponse(settings.portal_origin if kind == "customer" else settings.internal_origin, 302)
    set_session_cookie(response, session_token, login_state.surface)
    response.delete_cookie("fde_oidc", path="/v1/auth")
    ctx.db.delete(login_state)
    return response


def complete_native_login(ctx, login_state, principal):
    if (principal.kind != "internal" or login_state.surface != "internal"
            or not login_state.native_state or not login_state.native_challenge
            or not login_state.native_device_name):
        raise Problem(403, "internal_identity_required", "原生登录只对内部团队身份开放")
    code = secrets.token_urlsafe(40)
    grant = NativeLoginGrant(principal_id=principal.id, code_hash=digest(code),
        challenge=login_state.native_challenge, device_name=login_state.native_device_name,
        expires_at=utcnow() + timedelta(seconds=120))
    ctx.db.add(grant)
    ctx.db.flush()
    ctx.actor = Actor(principal.id, principal.kind, principal.is_admin)
    ctx.audit("identity.native_login_authorized", None, grant.id)
    response = RedirectResponse("fde-workbench://auth/callback?" + urlencode({
        "code": code, "state": login_state.native_state}), 302,
        headers={"Referrer-Policy": "no-referrer"})
    response.delete_cookie("fde_oidc", path="/v1/auth")
    ctx.db.delete(login_state)
    return response


@router.get("/v1/auth/me", response_model=CurrentPrincipalOutput, response_model_exclude_unset=True, openapi_extra=permission("private.read", "session"))
def me(ctx: Context = Depends(get_context)):
    return {**principal_summary(ctx.db, ctx.actor.id), "is_admin": ctx.actor.is_admin}


@router.get("/v1/auth/csrf", response_model=CsrfOutput, response_model_exclude_unset=True, openapi_extra=permission("private.read", "session"))
def csrf(ctx: Context = Depends(get_context)):
    if not ctx.actor.session_id:
        raise Problem(400, "session_required", "设备凭据不需要 CSRF 令牌")
    session = ctx.db.get(Session, ctx.actor.session_id)
    csrf_token = secrets.token_urlsafe(32)
    session.csrf_hash = digest(csrf_token)
    return {"csrf_token": csrf_token}


@router.post("/v1/auth/logout", response_model=LogoutOutput, response_model_exclude_unset=True, openapi_extra={**permission("private.edit", "session"), "x-no-idempotency": True})
def logout(ctx: Context = Depends(get_context)):
    if ctx.actor.session_id:
        session = ctx.db.get(Session, ctx.actor.session_id)
        session.revoked = True
    elif ctx.actor.device_id:
        ctx.db.get(Device, ctx.actor.device_id).revoked = True
    response = JSONResponse({"logged_out": True})
    response.delete_cookie("fde_internal")
    response.delete_cookie("fde_portal")
    ctx.audit("identity.logout", None, ctx.actor.id)
    return response


class DeviceInput(Schema):
    name: str = Field(min_length=1, max_length=100)


@router.post("/v1/devices", response_model=DeviceRegistrationOutput, response_model_exclude_unset=True, openapi_extra=permission("private.edit", "device"))
def register_device(data: DeviceInput, ctx: Context = Depends(get_context)):
    if not ctx.actor.session_id:
        raise Problem(403, "browser_login_required", "注册新设备须先在系统浏览器登录")
    ctx.require("private.edit", owner_id=ctx.actor.id)
    device, token = create_device(ctx.db, ctx.actor.id, data.name)
    ctx.audit("device.registered", None, device.id)
    return {**serialize(device, ["id", "name", "revision", "expires_at"]), "token": token}


@router.get("/v1/devices", response_model=Items[DeviceOutput], response_model_exclude_unset=True, openapi_extra=permission("private.read", "device"))
def devices(ctx: Context = Depends(get_context)):
    return {"items": [serialize(row, ["id", "name", "revision", "expires_at", "revoked"])
                      for row in ctx.db.scalars(select(Device).where(Device.principal_id == ctx.actor.id))]}


@router.delete("/v1/devices/{device_id}", response_model=DeviceRevocationOutput, response_model_exclude_unset=True, openapi_extra=permission("private.edit", "device"))
def revoke_device(device_id: str, ctx: Context = Depends(get_context)):
    device = ctx.get(Device, device_id, lock=True)
    ctx.require("private.edit", owner_id=device.principal_id)
    ctx.version(device)
    device.revoked = True
    device.revision += 1
    ctx.audit("device.revoked", None, device.id)
    ctx.emit("device.revoked", None, device.id, device.revision,
             audience="private", owner_id=ctx.actor.id)
    return {"id": device.id, "revoked": True, "revision": device.revision}


class RecordingTelemetryTrack(Schema):
    kind: Literal["screen", "system_audio", "microphone", "camera"]
    rms: float | None = Field(ge=0, le=1, allow_inf_nan=False, strict=True)
    seconds_since_sample: float | None = Field(ge=0, allow_inf_nan=False, strict=True)
    seconds_since_write: float | None = Field(ge=0, allow_inf_nan=False, strict=True)
    stalled: bool = Field(strict=True)


class DeviceTelemetryInput(Schema):
    agent_running: bool = Field(strict=True)
    pending_operations: int = Field(ge=0, le=1_000_000_000, strict=True)
    sync_conflict_count: int | None = Field(default=None, ge=0, le=9223372036854775807, strict=True,
        description="Persistent conflict records on this device for its current account, including preserved history; not an unresolved-conflict count. Omitted by older agents means unknown.")
    oldest_pending_at: AwareDatetime | None
    disk_available_bytes: int | None = Field(ge=0, le=9223372036854775807, strict=True)
    recording_state: Literal["prepared", "recording", "paused", "stopped", "interrupted"]
    recording_tracks: list[RecordingTelemetryTrack] = Field(max_length=8)
    pending_recording_duration_ms: int | None = Field(ge=0, le=9223372036854775807, strict=True,
        description="Union duration across tracks in each session, for sealed, uploadable segments awaiting cloud confirmation; excludes corrupt or unsealed tails.")


def _telemetry_device(ctx, device_id, *, write=False):
    if ctx.actor.device_id != device_id:
        raise Problem(403, "device_required", "遥测只能由对应设备凭据读取或上报")
    ctx.require("private.edit" if write else "private.read", owner_id=ctx.actor.id)
    if write:
        # Serialize first creation and later reports, and race safely with revocation.
        ctx.get(Device, device_id, lock=True)
    validate_device(ctx.db, ctx.actor, device_id)


@router.get("/v1/devices/{device_id}/telemetry", response_model=DeviceTelemetryCursorOutput,
            openapi_extra={**permission("private.read", "device_telemetry"), "x-device-id-param": "device_id"})
def telemetry_cursor(device_id: str, ctx: Context = Depends(get_context)):
    _telemetry_device(ctx, device_id)
    row = ctx.db.scalar(select(DeviceTelemetry).where(DeviceTelemetry.device_id == device_id))
    return {"device_id": device_id, "revision": row.revision if row else 0,
            "received_at": row.received_at if row else None}


@router.post("/v1/devices/{device_id}/telemetry", response_model=DeviceTelemetryReceiptOutput,
             openapi_extra={**permission("private.edit", "device_telemetry"), "x-device-id-param": "device_id"})
def report_telemetry(device_id: str, data: DeviceTelemetryInput, ctx: Context = Depends(get_context)):
    _telemetry_device(ctx, device_id, write=True)
    row = ctx.db.scalar(select(DeviceTelemetry).where(DeviceTelemetry.device_id == device_id).with_for_update())
    if row:
        ctx.version(row)
        row.revision += 1
    else:
        supplied = ctx.request.headers.get("if-match")
        if supplied is None:
            raise Problem(428, "revision_required", "首次设备报告也须提供 If-Match: 0")
        if supplied.strip('"') != "0":
            raise Problem(409, "revision_conflict", "此设备尚无报告，请使用当前修订号", current_revision=0)
        row = DeviceTelemetry(device_id=device_id)
        ctx.db.add(row)
    for key, value in data.model_dump().items():
        setattr(row, key, value)
    row.received_at = utcnow()
    # This is the latest operational observation, not a business activity event.
    ctx.db.flush()
    return serialize(row, ["id", "device_id", "revision", "received_at"])


class InviteInput(Schema):
    email: str = Field(pattern=r"^[^\s@]+@[^\s@]+\.[^\s@]+$", max_length=320)
    project_id: str
    role: Literal["customer_submitter", "customer_confirmer"]


@router.post("/v1/invitations", response_model=InvitationOutput, response_model_exclude_unset=True, openapi_extra=permission("project.manage", "invitation"))
def invite(data: InviteInput, ctx: Context = Depends(get_context)):
    ctx.require("project.manage", data.project_id)
    code = secrets.token_urlsafe(40)
    row = Invitation(email=data.email.casefold(), project_id=data.project_id, role=data.role,
                     token_hash=digest(code), expires_at=utcnow() + timedelta(days=7))
    ctx.db.add(row)
    ctx.db.flush()
    ctx.audit("customer.invited", data.project_id, row.id)
    return {"id": row.id, "code": code, "expires_at": row.expires_at,
            "delivery": "manual", "note": "邀请未自动发送"}


class AcceptInvite(Schema):
    code: str = Field(max_length=200)


@router.post("/v1/portal/invitations/accept", response_model=InvitationAcceptedOutput, response_model_exclude_unset=True, openapi_extra=permission("private.edit", "invitation"))
def accept_invite(data: AcceptInvite, ctx: Context = Depends(get_context)):
    invitation = ctx.db.scalar(select(Invitation).where(Invitation.token_hash == digest(data.code))
                               .with_for_update())
    principal = ctx.db.get(Principal, ctx.actor.id)
    if not invitation or invitation.expires_at <= utcnow() or invitation.accepted_by:
        raise Problem(410, "invitation_expired", "邀请不存在、已过期或已使用")
    if principal.kind != "customer" or principal.email.casefold() != invitation.email:
        raise Problem(403, "invitation_identity_mismatch", "请使用已受邀并验证邮箱的客户身份")
    from fde.access.service import accept_invitation_membership

    accept_invitation_membership(ctx.db, ctx.actor, invitation.project_id, invitation.role)
    invitation.accepted_by = ctx.actor.id
    ctx.audit("customer.invitation_accepted", invitation.project_id, invitation.id)
    return {"project_id": invitation.project_id, "role": invitation.role}


class HandoffInput(Schema):
    challenge: str = Field(pattern=r"^[A-Za-z0-9_-]{43}$")


@router.post("/v1/auth/handoffs", response_model=HandoffOutput, response_model_exclude_unset=True, openapi_extra=permission("private.edit", "session"))
def handoff(data: HandoffInput, ctx: Context = Depends(get_context)):
    if not ctx.actor.device_id:
        raise Problem(403, "device_required", "会话交接仅限已注册设备")
    ctx.require("private.edit", owner_id=ctx.actor.id)
    code = secrets.token_urlsafe(40)
    row = Handoff(principal_id=ctx.actor.id, device_id=ctx.actor.device_id,
        token_hash=digest(code), challenge=data.challenge, expires_at=utcnow() + timedelta(seconds=60))
    ctx.db.add(row)
    return {"code": code, "expires_at": row.expires_at}


class HandoffExchange(Schema):
    code: str = Field(max_length=200)
    verifier: str = Field(min_length=43, max_length=128)


@router.post("/v1/auth/handoffs/exchange", response_model=CsrfOutput, response_model_exclude_unset=True, openapi_extra=public_permission("auth.handoff"))
def exchange(data: HandoffExchange, request: Request, ctx: Context = Depends(get_context)):
    if request.headers.get("origin") != settings.internal_origin:
        raise Problem(403, "origin_denied", "会话交接仅限工作台入口")
    row = ctx.db.scalar(select(Handoff).where(Handoff.token_hash == digest(data.code)).with_for_update())
    if not row or row.consumed or row.expires_at <= utcnow() or row.challenge != challenge(data.verifier):
        raise Problem(401, "handoff_invalid", "会话交接无效或已使用")
    device = ctx.db.get(Device, row.device_id)
    principal = ctx.db.get(Principal, row.principal_id)
    if not device or device.revoked or device.expires_at <= utcnow() or not principal.active:
        raise Problem(401, "device_invalid", "设备已失效")
    row.consumed = True
    _, token, csrf_token = create_session(ctx.db, row.principal_id, "internal")
    response = JSONResponse({"csrf_token": csrf_token})
    set_session_cookie(response, token, "internal")
    return response

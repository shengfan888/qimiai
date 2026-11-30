"""Native login uses signed OIDC identity plus one-use, app-held PKCE proof."""
import secrets
from concurrent.futures import ThreadPoolExecutor
from datetime import timedelta
from http.cookies import SimpleCookie
from threading import Barrier
from types import SimpleNamespace
from urllib.parse import parse_qs, urlparse

import pytest
from fastapi.testclient import TestClient
from fde.audit.models import AuditRecord
from fde.core.config import settings
from fde.core.db import SessionLocal, utcnow
from fde.identity import routes
from fde.identity.models import (
    Device,
    IdempotencyRecord,
    LoginState,
    NativeLoginGrant,
    Principal,
    Session,
)
from fde.identity.service import digest
from sqlalchemy import func, select
from test_admin_reauthentication import provider as provider


def begin_native(client, provider, *, subject="native-user", groups=None):
    state, verifier = secrets.token_urlsafe(32), secrets.token_urlsafe(64)
    response = client.get("/v1/auth/native/start", params={
        "state": state, "challenge": routes.challenge(verifier), "device_name": "Native test Mac"},
        follow_redirects=False)
    assert response.status_code == 302, response.text
    params = {key: value[0] for key, value in parse_qs(urlparse(response.headers["location"]).query).items()}
    assert params["redirect_uri"] == settings.api_origin + "/v1/auth/callback"
    assert params["state"] != state and params["code_challenge"] != routes.challenge(verifier)
    provider.verifier = params["code_challenge"]
    now = int(utcnow().timestamp())
    claims = {"iss": settings.oidc_issuer, "aud": settings.oidc_client_id, "sub": subject,
        "nonce": params["nonce"], "iat": now, "exp": now + 300, "email_verified": True,
        "email": subject + "@test.invalid", "groups": groups if groups is not None
        else [settings.oidc_internal_group], "acr": "2"}
    return SimpleNamespace(params=params, state=state, verifier=verifier, claims=claims,
        cookie=SimpleCookie(response.headers["set-cookie"])["fde_oidc"].value)


def finish_native(client, provider, attempt, *, cookie=None):
    provider.token = provider.sign(attempt.claims)
    return client.get("/v1/auth/callback", params={"code": "provider-code", "state": attempt.params["state"]},
        headers={"Cookie": "fde_oidc=" + (attempt.cookie if cookie is None else cookie)},
        follow_redirects=False)


def grant_native(client, provider, *, subject="native-user"):
    attempt = begin_native(client, provider, subject=subject)
    response = finish_native(client, provider, attempt)
    assert response.status_code == 302, response.text
    target = urlparse(response.headers["location"])
    assert (target.scheme, target.netloc, target.path) == ("fde-workbench", "auth", "/callback")
    params = parse_qs(target.query)
    assert set(params) == {"code", "state"} and params["state"] == [attempt.state]
    assert "fde_internal=" not in response.headers.get("set-cookie", "")
    return {"code": params["code"][0], "verifier": attempt.verifier}


def test_native_login_issues_only_one_device_and_does_not_unlock_admin(client, provider, actors):
    payload = grant_native(client, provider, subject="admin")
    with SessionLocal() as db:
        grant = db.scalar(select(NativeLoginGrant))
        assert grant.code_hash == digest(payload["code"]) and not grant.consumed
        assert utcnow() + timedelta(seconds=110) < grant.expires_at <= utcnow() + timedelta(seconds=120)
        assert db.scalar(select(func.count()).select_from(Device)) == 0
        assert db.scalar(select(func.count()).select_from(Session)) == 0
        assert db.scalar(select(func.count()).select_from(LoginState)) == 0
    before = utcnow()
    response = client.post("/v1/auth/native/exchange", json=payload)
    assert response.status_code == 200, response.text
    result = response.json()
    assert set(result) == {"account_id", "device_id", "token", "expires_at"}
    assert result["account_id"] == actors["admin"].id
    assert response.headers["cache-control"] == "no-store"
    bearer = {"Authorization": "Bearer " + result["token"]}
    assert client.get("/v1/auth/me", headers=bearer).json()["id"] == actors["admin"].id
    denied = client.get("/v1/auth/admin/unlock", headers=bearer)
    assert denied.status_code == 403 and denied.json()["code"] == "admin_reauthentication_required"
    assert client.post("/v1/auth/native/exchange", json=payload,
                       headers={"Idempotency-Key": "same-native-login"}).status_code == 401
    with SessionLocal() as db:
        device = db.get(Device, result["device_id"])
        assert device.token_hash == digest(result["token"]) and device.name == "Native test Mac"
        assert before + timedelta(days=30) <= device.expires_at <= utcnow() + timedelta(days=30)
        assert db.scalar(select(func.count()).select_from(Device)) == 1
        assert db.scalar(select(func.count()).select_from(IdempotencyRecord)) == 0
        audit = db.scalar(select(AuditRecord).where(AuditRecord.action == "device.registered"))
        assert audit.actor_id == actors["admin"].id and audit.details == {"login_flow": "native"}


def test_native_pkce_failure_preserves_grant_and_success_is_concurrent_once(client, provider):
    payload = grant_native(client, provider)
    rejected = client.post("/v1/auth/native/exchange", json={**payload, "verifier": "wrong" * 12})
    assert rejected.status_code == 401 and rejected.json()["code"] == "native_login_invalid"
    with SessionLocal() as db:
        assert db.scalar(select(NativeLoginGrant)).consumed is False
    from fde.main import app

    barrier = Barrier(2)

    def exchange():
        parallel_client = TestClient(app)
        try:
            barrier.wait(timeout=10)
            return parallel_client.post("/v1/auth/native/exchange", json=payload)
        finally:
            parallel_client.close()

    with ThreadPoolExecutor(max_workers=2) as executor:
        results = list(executor.map(lambda _: exchange(), range(2)))
    assert sorted(result.status_code for result in results) == [200, 401]
    with SessionLocal() as db:
        assert db.scalar(select(func.count()).select_from(Device)) == 1
        assert db.scalar(select(NativeLoginGrant)).consumed is True


@pytest.mark.parametrize("changed", ["expired", "inactive", "customer"])
def test_native_exchange_rechecks_expiry_and_current_identity(client, provider, changed):
    payload = grant_native(client, provider)
    with SessionLocal.begin() as db:
        grant = db.scalar(select(NativeLoginGrant))
        if changed == "expired":
            grant.expires_at = utcnow() - timedelta(seconds=1)
        elif changed == "inactive":
            db.get(Principal, grant.principal_id).active = False
        else:
            db.get(Principal, grant.principal_id).kind = "customer"
    response = client.post("/v1/auth/native/exchange", json=payload)
    assert response.status_code == (401 if changed == "expired" else 403)
    with SessionLocal() as db:
        assert db.scalar(select(NativeLoginGrant)).consumed is False
        assert db.scalar(select(func.count()).select_from(Device)) == 0


def test_native_callback_rejects_customer_wrong_cookie_and_invalid_token(client, provider):
    attempt = begin_native(client, provider)
    assert finish_native(client, provider, attempt, cookie="different-browser").status_code == 400
    attempt.claims["nonce"] = "wrong-nonce"
    invalid = finish_native(client, provider, attempt)
    assert invalid.status_code == 401 and invalid.json()["code"] == "oidc_validation_failed"
    customer = begin_native(client, provider, subject="portal-user", groups=[])
    denied = finish_native(client, provider, customer)
    assert denied.status_code == 403 and denied.json()["code"] == "internal_identity_required"
    with SessionLocal() as db:
        assert db.scalar(select(func.count()).select_from(NativeLoginGrant)) == 0
        assert db.scalar(select(func.count()).select_from(Device)) == 0


def test_native_start_rejects_custom_redirect_and_bounds_pkce(client, provider):
    params = {"state": secrets.token_urlsafe(32), "challenge": routes.challenge("v" * 43),
              "device_name": "Mac"}
    assert client.get("/v1/auth/native/start", params={**params, "redirect_uri": "https://evil.invalid"},
                      follow_redirects=False).status_code == 422
    for change in ({"state": "short"}, {"challenge": "not-s256"}, {"device_name": ""}):
        assert client.get("/v1/auth/native/start", params={**params, **change},
                          follow_redirects=False).status_code == 422
    with SessionLocal() as db:
        assert db.scalar(select(func.count()).select_from(LoginState)) == 0


def test_standard_web_login_remains_a_browser_session(client, provider):
    response = client.get("/v1/auth/login", follow_redirects=False)
    assert response.status_code == 302
    params = {key: value[0] for key, value in parse_qs(urlparse(response.headers["location"]).query).items()}
    now = int(utcnow().timestamp())
    provider.verifier = params["code_challenge"]
    provider.token = provider.sign({"iss": settings.oidc_issuer, "aud": settings.oidc_client_id,
        "sub": "web-user", "nonce": params["nonce"], "iat": now, "exp": now + 300,
        "email": "web@test.invalid", "email_verified": True,
        "groups": [settings.oidc_internal_group], "acr": "2"})
    cookie = SimpleCookie(response.headers["set-cookie"])["fde_oidc"].value
    callback = client.get("/v1/auth/callback", params={"code": "code", "state": params["state"]},
        headers={"Cookie": "fde_oidc=" + cookie}, follow_redirects=False)
    assert callback.status_code == 302 and callback.headers["location"] == settings.internal_origin
    assert "fde_internal=" in callback.headers["set-cookie"]
    with SessionLocal() as db:
        assert db.scalar(select(func.count()).select_from(NativeLoginGrant)) == 0
        assert db.scalar(select(Session)).admin_unlocked_until is None

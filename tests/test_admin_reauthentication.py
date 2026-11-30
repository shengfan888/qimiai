import secrets
from datetime import timedelta
from http.cookies import SimpleCookie
from types import SimpleNamespace
from urllib.parse import parse_qs, urlparse

import httpx
import jwt
import pytest
from cryptography.hazmat.primitives.asymmetric import ec
from fde.core.config import settings
from fde.core.db import SessionLocal, utcnow
from fde.identity import routes
from fde.identity.models import Device, LoginState, Principal, Session
from fde.identity.service import create_session, digest
from sqlalchemy import func, select


@pytest.fixture
def credentials(actors):
    result = {}
    with SessionLocal.begin() as db:
        for name, actor in actors.items():
            surface = "internal" if actor.kind == "internal" else "portal"
            session, token, csrf = create_session(db, actor.id, surface)
            result[name] = SimpleNamespace(id=session.id, principal_id=actor.id, headers={
                "Cookie": f"fde_{surface}={token}", "X-CSRF-Token": csrf,
                "Origin": settings.internal_origin if surface == "internal" else settings.portal_origin,
            })
        token = secrets.token_urlsafe(32)
        db.add(Device(principal_id=actors["admin"].id, name="admin-device", token_hash=digest(token),
                      expires_at=utcnow() + timedelta(days=1)))
        result["device"] = {"Authorization": f"Bearer {token}"}
    return result


@pytest.fixture
def provider(monkeypatch):
    """Use real signed ID tokens; only the provider's network boundary is replaced."""
    signing_key = ec.generate_private_key(ec.SECP256R1())
    monkeypatch.setattr(settings, "oidc_issuer", "https://test.invalid")
    monkeypatch.setattr(routes, "discovery", lambda: {
        "authorization_endpoint": "https://test.invalid/authorize",
        "token_endpoint": "https://test.invalid/token",
        "jwks_uri": "https://test.invalid/keys",
    })
    monkeypatch.setattr(routes.jwt, "PyJWKClient", lambda *args, **kwargs: SimpleNamespace(
        get_signing_key_from_jwt=lambda token: SimpleNamespace(key=signing_key.public_key())))
    result = SimpleNamespace(token="", before_exchange=None, verifier=None)

    def exchange(url, *, data, timeout):
        assert url == "https://test.invalid/token"
        assert routes.challenge(data["code_verifier"]) == result.verifier
        if result.before_exchange:
            result.before_exchange()
        return httpx.Response(200, json={"id_token": result.token},
                              request=httpx.Request("POST", url))

    monkeypatch.setattr(routes.httpx, "post", exchange)
    result.sign = lambda claims: jwt.encode(claims, signing_key, algorithm="ES256")
    return result


def begin_unlock(client, credential, provider):
    response = client.get("/v1/auth/admin/unlock", headers=credential.headers, follow_redirects=False)
    assert response.status_code == 302, response.text
    params = {key: values[0] for key, values in parse_qs(urlparse(response.headers["location"]).query).items()}
    assert params["prompt"] == "login" and params["max_age"] == "0"
    assert params["code_challenge_method"] == "S256"
    provider.verifier = params["code_challenge"]
    cookie = SimpleCookie(response.headers["set-cookie"])["fde_oidc"].value
    now = int(utcnow().timestamp())
    claims = {"iss": settings.oidc_issuer, "aud": settings.oidc_client_id,
              "sub": "admin", "nonce": params["nonce"], "iat": now,
              "exp": now + 300, "auth_time": now, "acr": "2", "amr": ["pwd", "otp"],
              "email": "admin@test.invalid", "email_verified": True,
              "groups": [settings.oidc_internal_group]}
    return SimpleNamespace(params=params, cookie=cookie, claims=claims)


def finish_unlock(client, credential, provider, attempt):
    provider.token = provider.sign(attempt.claims)
    headers = {**credential.headers, "Cookie": credential.headers.get("Cookie", "")
               + f"; fde_oidc={attempt.cookie}"}
    return client.get("/v1/auth/callback", params={"state": attempt.params["state"], "code": "code"},
                      headers=headers, follow_redirects=False)


def unlock(client, credential, provider):
    attempt = begin_unlock(client, credential, provider)
    response = finish_unlock(client, credential, provider, attempt)
    assert response.status_code == 302, response.text
    assert response.headers["location"] == settings.internal_origin + "/#/management"
    assert "fde_internal=" not in response.headers.get("set-cookie", "")
    return response


def test_locked_admin_and_nonadmin_boundaries(client, credentials, provider):
    admin = credentials["admin"]
    assert client.get("/v1/auth/admin/status", headers=admin.headers).json() == {
        "is_admin": True, "unlocked": False, "expires_at": None}
    for path in ("/v1/admin/status", "/v1/customer-orgs"):
        response = client.get(path, headers=admin.headers)
        assert response.status_code == 403
        assert response.json()["code"] == "admin_reauthentication_required"
    response = client.post("/v1/customer-orgs", json={"name": "blocked"}, headers=admin.headers)
    assert response.status_code == 403  # Gate precedes idempotency validation, too.
    assert client.get("/v1/auth/admin/status", headers=credentials["editor"].headers).json() == {
        "is_admin": False, "unlocked": False, "expires_at": None}
    response = client.get("/v1/auth/admin/unlock", headers=credentials["editor"].headers)
    assert response.status_code == 403 and response.json()["code"] == "admin_required"
    assert client.get("/v1/auth/admin/status", headers=credentials["device"]).json() == {
        "is_admin": True, "unlocked": False, "expires_at": None}
    assert client.get("/v1/auth/admin/unlock", headers=credentials["device"]).status_code == 403


def test_fresh_reauthentication_unlocks_only_original_session(client, credentials, provider):
    admin = credentials["admin"]
    before = utcnow()
    unlock(client, admin, provider)
    status = client.get("/v1/auth/admin/status", headers=admin.headers).json()
    assert status["is_admin"] is True and status["unlocked"] is True
    with SessionLocal() as db:
        session = db.get(Session, admin.id)
        assert before + timedelta(minutes=14) < session.admin_unlocked_until <= utcnow() + timedelta(minutes=15)
        assert session.admin_reauth_state_hash is None
        assert db.scalar(select(func.count()).select_from(Session)) == len(credentials) - 1
        assert db.scalar(select(func.count()).select_from(LoginState)) == 0
    assert client.get("/v1/customer-orgs", headers=admin.headers).status_code == 200
    for path in ("/v1/customer-orgs", "/v1/admin/status"):
        response = client.get(path, headers=credentials["device"])
        assert response.status_code == 403 and response.json()["code"] == "admin_reauthentication_required"
    # The original device still has its ordinary project ACL.
    org = client.post("/v1/customer-orgs", json={"name": "test"},
                      headers={**admin.headers, "Idempotency-Key": "create-test-org"}).json()
    project = client.post("/v1/projects", json={"name": "work", "customer_org_id": org["id"]},
                          headers={**credentials["device"], "Idempotency-Key": "create-device-project"})
    assert project.status_code == 200, project.text
    assert client.get(f"/v1/projects/{project.json()['id']}", headers=credentials["device"]).status_code == 200


@pytest.mark.parametrize("invalid", ["missing", "stale", "future", "boolean", "wrong_subject", "wrong_nonce", "bad_signature"])
def test_invalid_signed_identity_or_freshness_consumes_attempt(client, credentials, provider, invalid):
    admin = credentials["admin"]
    attempt = begin_unlock(client, admin, provider)
    if invalid == "missing":
        attempt.claims.pop("auth_time")
    elif invalid == "stale":
        attempt.claims["auth_time"] -= 60
    elif invalid == "future":
        attempt.claims["auth_time"] += 60
    elif invalid == "boolean":
        attempt.claims["auth_time"] = True
    elif invalid == "wrong_subject":
        attempt.claims["sub"] = "editor"
    elif invalid == "wrong_nonce":
        attempt.claims["nonce"] = "different-login"
    else:
        other_key = ec.generate_private_key(ec.SECP256R1())
        provider.sign = lambda claims: jwt.encode(claims, other_key, algorithm="ES256")
    response = finish_unlock(client, admin, provider, attempt)
    assert response.status_code in {401, 403}, response.text
    expected = ("admin_identity_changed" if invalid == "wrong_subject" else
                "oidc_validation_failed" if invalid in {"wrong_nonce", "bad_signature"} else
                "admin_reauthentication_stale")
    assert response.json()["code"] == expected
    assert client.get("/v1/auth/admin/status", headers=admin.headers).json()["unlocked"] is False
    replay = finish_unlock(client, admin, provider, attempt)
    assert replay.status_code == 400 and replay.json()["code"] == "oauth_state_invalid"
    with SessionLocal() as db:
        assert db.scalar(select(func.count()).select_from(Principal)) == len(credentials) - 1
        assert db.scalar(select(func.count()).select_from(LoginState)) == 0


@pytest.mark.parametrize("changed", ["different_session", "missing_cookie", "revoked", "expired", "inactive", "role_removed"])
def test_callback_rechecks_original_session_and_principal(client, credentials, provider, changed):
    admin = credentials["admin"]
    attempt = begin_unlock(client, admin, provider)
    callback_credential = admin
    with SessionLocal.begin() as db:
        if changed == "different_session":
            _, token, _ = create_session(db, admin.principal_id, "internal")
            callback_credential = SimpleNamespace(headers={"Cookie": f"fde_internal={token}"})
        elif changed == "missing_cookie":
            callback_credential = SimpleNamespace(headers={})
        elif changed == "revoked":
            db.get(Session, admin.id).revoked = True
        elif changed == "expired":
            db.get(Session, admin.id).expires_at = utcnow() - timedelta(seconds=1)
        elif changed == "inactive":
            db.get(Principal, admin.principal_id).active = False
        else:
            db.get(Principal, admin.principal_id).is_admin = False
    response = finish_unlock(client, callback_credential, provider, attempt)
    assert response.status_code in {401, 403}, response.text
    with SessionLocal() as db:
        assert db.get(Session, admin.id).admin_unlocked_until is None
        assert db.scalar(select(func.count()).select_from(LoginState)) == 0


@pytest.mark.parametrize("changed", ["expired_grant", "revoked_session", "expired_session", "inactive_principal", "role_removed"])
def test_grant_expiry_and_revocation_are_enforced(client, credentials, provider, changed):
    admin = credentials["admin"]
    unlock(client, admin, provider)
    with SessionLocal.begin() as db:
        session = db.get(Session, admin.id)
        if changed == "expired_grant":
            session.admin_unlocked_until = utcnow() - timedelta(seconds=1)
        elif changed == "revoked_session":
            session.revoked = True
        elif changed == "expired_session":
            session.expires_at = utcnow() - timedelta(seconds=1)
        elif changed == "inactive_principal":
            db.get(Principal, admin.principal_id).active = False
        else:
            db.get(Principal, admin.principal_id).is_admin = False
    response = client.get("/v1/customer-orgs", headers=admin.headers)
    assert response.status_code in {401, 403}, response.text


def test_explicit_lock_blocks_cached_mutation_and_cancels_pending_attempt(client, credentials, provider):
    admin = credentials["admin"]
    unlock(client, admin, provider)
    headers = {**admin.headers, "Idempotency-Key": "same-admin-mutation"}
    first = client.post("/v1/customer-orgs", json={"name": "once"}, headers=headers)
    assert first.status_code == 200
    replay = client.post("/v1/customer-orgs", json={"name": "once"}, headers=headers)
    assert replay.status_code == 200 and replay.headers["Idempotency-Replayed"] == "true"
    pending = begin_unlock(client, admin, provider)
    assert client.post("/v1/auth/admin/lock", headers={"Cookie": admin.headers["Cookie"]}).status_code == 403
    response = client.post("/v1/auth/admin/lock", headers=admin.headers)
    assert response.status_code == 200 and response.json() == {"locked": True}
    locked_replay = client.post("/v1/customer-orgs", json={"name": "once"}, headers=headers)
    assert locked_replay.status_code == 403
    assert locked_replay.json()["code"] == "admin_reauthentication_required"
    assert finish_unlock(client, admin, provider, pending).status_code == 400
    unlock(client, admin, provider)
    replay = client.post("/v1/customer-orgs", json={"name": "once"}, headers=headers)
    assert replay.status_code == 200 and replay.json() == first.json()


def test_explicit_lock_invalidates_callback_already_exchanging_token(client, credentials, provider):
    admin = credentials["admin"]
    attempt = begin_unlock(client, admin, provider)

    def lock_during_exchange():
        response = client.post("/v1/auth/admin/lock", headers=admin.headers)
        assert response.status_code == 200

    provider.before_exchange = lock_during_exchange
    response = finish_unlock(client, admin, provider, attempt)
    assert response.status_code == 403 and response.json()["code"] == "admin_reauthentication_invalid"
    assert client.get("/v1/auth/admin/status", headers=admin.headers).json()["unlocked"] is False

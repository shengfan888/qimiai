"""Exercise actual local Keycloak authorization-code+PKCE, BFF cookie and CSRF flow."""
import secrets
from html.parser import HTMLParser
from urllib.parse import urlparse

import httpx
from fastapi.testclient import TestClient
from fde.core.config import settings
from fde.main import app


class LoginForm(HTMLParser):
    def __init__(self):
        super().__init__()
        self.action = None
        self.hidden = {}
        self.inputs = []

    def handle_starttag(self, tag, attrs):
        attrs = dict(attrs)
        if tag == "input" and attrs.get("name"):
            self.inputs.append(attrs["name"])
        if tag == "form" and attrs.get("id") == "kc-form-login":
            self.action = attrs["action"]
        if tag == "input" and attrs.get("type") == "hidden" and attrs.get("name"):
            self.hidden[attrs["name"]] = attrs.get("value", "")


def smoke(surface, username, password):
    with TestClient(app, base_url="http://localhost:8000") as api, httpx.Client(timeout=15, follow_redirects=False) as browser:
        response = api.get("/v1/auth/login", params={"surface": surface}, follow_redirects=False)
        assert response.status_code == 302, response.status_code
        login_page = browser.get(response.headers["location"])
        # Keycloak treats localhost as a secure browser context. httpx does not implement
        # that browser exception; bridge only this bundled loopback HTTP test realm.
        assert urlparse(str(login_page.url)).hostname == "localhost"
        for cookie in browser.cookies.jar:
            cookie.secure = False
        form = LoginForm()
        form.feed(login_page.text)
        assert form.action, "Local IdP did not return the expected login form"
        login = browser.post(form.action, data={**form.hidden, "username": username, "password": password})
        if login.status_code != 302:
            next_form = LoginForm()
            next_form.feed(login.text)
            raise AssertionError(f"Local login returned HTTP {login.status_code}; next form fields: {next_form.inputs}")
        location = urlparse(login.headers["location"])
        assert location.path == "/v1/auth/callback", "IdP requires another enrollment step"
        callback = api.get(location.path + "?" + location.query, follow_redirects=False)
        assert callback.status_code == 302, callback.status_code
        me = api.get("/v1/auth/me", params={"surface": surface})
        assert me.status_code == 200, me.status_code
        assert me.json()["kind"] == ("customer" if surface == "portal" else "internal")
        csrf = api.get("/v1/auth/csrf", params={"surface": surface}).json()["csrf_token"]
        origin = settings.portal_origin if surface == "portal" else settings.internal_origin
        denied = api.post("/v1/auth/logout", params={"surface": surface})
        assert denied.status_code == 403
        if surface == "internal":
            registered = api.post("/v1/devices", json={"name": "local-oidc-smoke"}, headers={
                "Origin": origin, "X-CSRF-Token": csrf, "Idempotency-Key": secrets.token_hex(16)})
            assert registered.status_code == 200, registered.status_code
            device = registered.json()
            revoked = api.delete(f"/v1/devices/{device['id']}", headers={"Origin": origin,
                "X-CSRF-Token": csrf, "Idempotency-Key": secrets.token_hex(16), "If-Match": str(device["revision"])})
            assert revoked.status_code == 200
        logged_out = api.post("/v1/auth/logout", params={"surface": surface},
                             headers={"Origin": origin, "X-CSRF-Token": csrf})
        assert logged_out.status_code == 200
        assert api.get("/v1/auth/me", params={"surface": surface}).status_code == 401
    print(f"Local OIDC {surface}: authorization code + PKCE, issuer/JWKS, session, CSRF, logout passed")


if __name__ == "__main__":
    if settings.environment != "development" or settings.oidc_issuer != "http://localhost:8080/realms/fde":
        raise SystemExit("Only the bundled development realm is supported")
    settings.cookie_secure = False
    settings.oidc_require_mfa = False
    smoke("internal", "internal", "fde-local-internal-only")
    smoke("portal", "customer", "fde-local-customer-only")

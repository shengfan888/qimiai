import os
import secrets
from datetime import timedelta

os.environ["FDE_ENVIRONMENT"] = "test"
os.environ["FDE_DATABASE_URL"] = os.environ.get(
    "FDE_TEST_DATABASE_URL", "postgresql+psycopg://fde:fde-local@127.0.0.1:55432/fde_test")
os.environ["FDE_PARSER_MODE"] = "subprocess"

import psycopg
import pytest
from alembic import command
from alembic.config import Config
from fastapi.testclient import TestClient
from fde.core.db import Base, SessionLocal, engine, load_models, utcnow
from fde.identity.models import Device, Principal
from fde.identity.service import Actor, create_session, digest
from sqlalchemy import text
from sqlalchemy.engine import make_url


@pytest.fixture(scope="session", autouse=True)
def database():
    url = make_url(os.environ["FDE_DATABASE_URL"])
    if not url.database.startswith("fde_test"):
        raise RuntimeError("Tests only manage a dedicated fde_test* database")
    admin_dsn = url.set(database="postgres", drivername="postgresql").render_as_string(hide_password=False)
    with psycopg.connect(admin_dsn, autocommit=True) as conn:
        exists = conn.execute("SELECT 1 FROM pg_database WHERE datname=%s", (url.database,)).fetchone()
        if not exists:
            from psycopg import sql
            conn.execute(sql.SQL("CREATE DATABASE {}").format(sql.Identifier(url.database)))
    load_models()
    command.upgrade(Config("alembic.ini"), "head")
    yield
    engine.dispose()


@pytest.fixture(autouse=True)
def clean(database):
    tables = ", ".join(f'"{table.schema}"."{table.name}"' for table in Base.metadata.sorted_tables)
    with engine.begin() as conn:
        conn.execute(text("TRUNCATE " + tables + " RESTART IDENTITY CASCADE"))
        conn.execute(text("INSERT INTO notifications.event_state (id,last_position,floor_position) VALUES (1,0,0)"))
        conn.execute(text("INSERT INTO processing.runtime_state (id,generation,recovery_mode) VALUES (1,1,false)"))


@pytest.fixture
def db():
    with SessionLocal() as session:
        yield session
        session.rollback()


@pytest.fixture
def actors():
    result = {}
    with SessionLocal.begin() as session:
        for name in ("admin", "editor", "viewer", "customer", "other_customer"):
            kind = "customer" if "customer" in name else "internal"
            row = Principal(issuer="https://test.invalid", subject=name, email=f"{name}@test.invalid",
                            email_verified=True, display_name=name, kind=kind, is_admin=name == "admin")
            session.add(row)
            session.flush()
            result[name] = Actor(row.id, kind, row.is_admin)
    return result


@pytest.fixture
def headers(actors):
    credentials = {}
    administrator = None
    with SessionLocal.begin() as session:
        for name, actor in actors.items():
            if actor.kind == "internal":
                token = secrets.token_urlsafe(32)
                device = Device(principal_id=actor.id, name=f"test-{name}", token_hash=digest(token),
                                expires_at=utcnow() + timedelta(days=1))
                session.add(device)
                session.flush()
                credentials[name] = {"Authorization": f"Bearer {token}"}
                actors[name] = Actor(actor.id, actor.kind, actor.is_admin, device_id=device.id)
                if actor.is_admin:
                    browser, cookie, csrf = create_session(session, actor.id, "internal")
                    browser.admin_unlocked_until = utcnow() + timedelta(minutes=15)
                    administrator = {"Cookie": f"fde_internal={cookie}", "X-CSRF-Token": csrf,
                                     "Origin": "http://localhost:5173"}
            else:
                _, token, csrf = create_session(session, actor.id, "portal")
                credentials[name] = {"Cookie": f"fde_portal={token}", "X-CSRF-Token": csrf,
                                     "Origin": "http://localhost:5174"}

    def make(name="admin", revision=None, admin_session=False, **overrides):
        credential = administrator if admin_session and name == "admin" else credentials[name]
        result = {**credential, "Idempotency-Key": secrets.token_hex(16)}
        if revision is not None:
            result["If-Match"] = str(revision)
        result.update(overrides)
        return result
    return make


@pytest.fixture
def client():
    from fde.main import app
    # No lifespan LISTEN task for request-local tests; dispatcher tested independently.
    return TestClient(app)


@pytest.fixture
def project(client, headers, actors):
    org_response = client.post("/v1/customer-orgs", json={"name": "样例客户"}, headers=headers(admin_session=True))
    assert org_response.status_code == 200, org_response.text
    org = org_response.json()
    response = client.post("/v1/projects", json={"name": "样例项目", "customer_org_id": org["id"]}, headers=headers())
    assert response.status_code == 200, response.text
    project = response.json()
    for name, role in (("editor", "editor"), ("viewer", "viewer"), ("customer", "customer_confirmer")):
        response = client.put(f"/v1/projects/{project['id']}/members/{actors[name].id}",
                              json={"role": role}, headers=headers(revision=project["revision"]))
        assert response.status_code == 200, response.text
        project = client.get(f"/v1/projects/{project['id']}", headers=headers()).json()
    return project

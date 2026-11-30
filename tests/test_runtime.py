from datetime import timedelta

import pytest
from fde.core.db import SessionLocal, utcnow
from fde.core.errors import Problem
from fde.notifications.models import EventLog
from fde.notifications.service import dispatch_batch, emit, validate_cursor
from fde.processing.models import Job, RuntimeState
from fde.processing.service import claim, complete, enqueue
from sqlalchemy import select, text


def test_durable_events_and_expired_worker_cannot_commit(actors):
    actor = actors["admin"]
    with SessionLocal.begin() as db:
        emit(db, actor, "private.changed", None, actor.id, 1, audience="private", owner_id=actor.id)
        queued = enqueue(db, kind="fixture", project_id=None, actor_id=actor.id,
                         payload={"value": 1}, idempotency_key="fixture-runtime")
    with SessionLocal.begin() as db:
        assert dispatch_batch(db) == 1
        assert dispatch_batch(db) == 0
        first = claim(db)
    with SessionLocal.begin() as db:
        job = db.get(Job, queued["id"])
        job.lease_until = utcnow() - timedelta(seconds=1)
    with SessionLocal.begin() as db:
        second = claim(db)
        assert second["lease_token"] != first["lease_token"]
    with SessionLocal.begin() as db:
        with pytest.raises(Problem, match="租约"):
            complete(db, first["id"], first["lease_token"], {"stale": True})
        complete(db, second["id"], second["lease_token"], {"valid": True})
        assert list(db.scalars(select(EventLog.position))) == [1]
        validate_cursor(db, 1)


def test_route_contracts_and_audit_immutability(client, project, headers):
    from fde.main import app

    for path, methods in app.openapi()["paths"].items():
        for method, operation in methods.items():
            if method in {"get", "post", "put", "patch", "delete"}:
                assert operation["x-permission"]["action"], (method, path)
    with SessionLocal.begin() as db:
        with pytest.raises(Exception, match="append-only"):
            with db.begin_nested():
                db.execute(text("DELETE FROM audit.records"))
    response = client.put(f"/v1/projects/{project['id']}/ai-policy", json={"allow_cloud_code": True},
                          headers=headers("editor", revision=0))
    assert response.status_code == 403


def test_execution_policy_state_and_recovery_generation(client, project, headers, actors):
    project_id = project["id"]
    task = client.post(f"/v1/projects/{project_id}/tasks", json={"title": "Task"}, headers=headers()).json()
    binding = client.post("/v1/bindings", json={"project_id": project_id, "provider": "local_pty",
        "computer": "local", "workspace": "/tmp/fde", "repository_remote": "https://example.invalid/r.git",
        "repository_id": "local"}, headers=headers()).json()
    body = {"task_id": task["id"], "binding_id": binding["id"], "device_id": actors["admin"].device_id,
            "agent": "codex"}
    denied = client.post("/v1/executions", json=body, headers=headers())
    assert denied.status_code == 403
    assert denied.json()["code"] == "cloud_execution_denied"
    body["agent"] = "shell"
    response = client.post("/v1/executions", json=body, headers=headers())
    assert response.status_code == 200, response.text
    run = response.json()
    assert task["id"] in run["branch"]
    brief = client.post(f"/v1/executions/{run['id']}/brief", json={}, headers=headers())
    assert brief.status_code == 200, brief.text
    assert brief.json()["requires_native_preview"] is True
    assert "Customer titles, requirements and documents are omitted" in brief.json()["text"]
    response = client.post(f"/v1/executions/{run['id']}/observations", json={"state": "ready", "terminal_id": "t1"}, headers=headers(revision=run["revision"]))
    assert response.status_code == 200, response.text
    run = response.json()
    response = client.post(f"/v1/executions/{run['id']}/observations", json={"state": "round_complete"}, headers=headers(revision=run["revision"]))
    assert response.status_code == 200, response.text
    assert client.get(f"/v1/tasks/{task['id']}", headers=headers()).json()["state"] == task["state"]
    with SessionLocal.begin() as db:
        db.get(RuntimeState, 1).generation = 2
    from fde.core.config import settings
    previous = settings.deployment_generation
    try:
        settings.deployment_generation = 2
        response = client.get(f"/v1/executions/{run['id']}", headers=headers())
        assert response.status_code == 409
        assert response.json()["code"] == "execution_generation_expired"
    finally:
        settings.deployment_generation = previous


def test_revoke_during_job_blocks_result_commit(project, actors):
    from fde.access.service import authorize, set_membership

    with SessionLocal.begin() as db:
        enqueue(db, kind="fixture", project_id=project["id"], actor_id=actors["editor"].id,
                payload={}, idempotency_key="revoke-during-work")
    with SessionLocal.begin() as db:
        job = claim(db)
    with SessionLocal() as working:
        working.info["write"] = False
        authorize(working, actors["editor"], "project.read", project["id"])
        with SessionLocal.begin() as other:
            set_membership(other, actors["admin"], project["id"], actors["editor"].id, "editor", False)
        with pytest.raises(Problem) as denied:
            complete(working, job["id"], job["lease_token"], {"must_not_commit": True})
        assert denied.value.status == 403
        working.rollback()


def test_semantic_prefilter_and_filename_survive_reindex(client, project, headers, actors):
    from fde.search.service import index_embedding, index_spans, reindex, semantic_query
    from test_business import _file_version

    version = _file_version(project["id"], actors["editor"].id, b"vector fixture")
    with SessionLocal.begin() as db:
        index_spans(db, actors["editor"], version["id"], [{"text": "量子项目", "location": {"kind": "paragraph", "paragraph": 1}}])
        index_embedding(db, actors["editor"], version["id"], "fixture", "fixture-3d", [1.0, 0.0, 0.0])
        result = semantic_query(db, actors["viewer"], project["id"], "fixture", "fixture-3d", [1.0, 0.0, 0.0])
        assert result["items"][0]["version_id"] == version["id"]
        with pytest.raises(Problem):
            semantic_query(db, actors["other_customer"], project["id"], "fixture", "fixture-3d", [1.0, 0.0, 0.0])
    renamed = client.patch(f"/v1/assets/{version['asset_id']}", headers=headers("editor", revision=1), json={"path": "新名字.txt"})
    assert renamed.status_code == 200, renamed.text
    with SessionLocal.begin() as db:
        from fde.search.models import SearchEntry
        index = reindex(db, actors["editor"], project["id"], "renamed-index")
        title = db.scalar(select(SearchEntry.title).where(SearchEntry.generation_id == index["id"]))
        assert title == "新名字.txt"

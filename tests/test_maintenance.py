from datetime import timedelta

import pytest
from fde.core.db import SessionLocal, utcnow
from fde.core.errors import Problem
from fde.model_gateway.models import ModelInvocation
from fde.processing.maintenance import KINDS, schedule_due
from fde.processing.models import Job, RuntimeState
from fde.processing.service import claim, enqueue, storage_effect
from fde.processing.worker import run_once
from sqlalchemy import func, select
from test_assets import commit, ok, verified_upload


def test_deleted_source_removes_cached_body_without_reexecuting(client, headers, project):
    from fde.identity.models import IdempotencyRecord
    from fde.ingestion.models import ProcessingResult

    version = ok(commit(client, headers, verified_upload(client, headers, project["id"], b"source")))
    for _ in range(4):
        run_once()
    parsed = ok(client.get(f"/v1/assets/versions/{version['id']}/processing-results", headers=headers()))["items"][0]
    fixed_headers = headers()
    path = f"/v1/ingestion/results/{parsed['id']}/corrections"
    body = {"text": "private cached correction text", "note": "synthetic local check"}
    response = ok(client.post(path, headers=fixed_headers, json=body))
    assert response["spans"][0]["text"] == body["text"]
    run = ok(client.post("/v1/agent-runs", headers=headers(), json={
        "project_id": project["id"], "version_ids": [version["id"]],
        "provider": "deterministic", "model": "fixture-v1"}))
    assert run_once()
    run = ok(client.get(f"/v1/agent-runs/{run['id']}", headers=headers()))
    assert run["candidates"]
    asset = ok(client.get(f"/v1/assets/{version['asset_id']}", headers=headers()))
    ok(client.delete(f"/v1/assets/{asset['id']}", headers=headers(revision=asset["revision"])))
    replay = client.post(path, headers=fixed_headers, json=body)
    assert replay.status_code == 410 and body["text"] not in replay.text
    assert replay.json()["code"] == "idempotency_source_invalidated"
    cancelled = ok(client.post(f"/v1/agent-runs/{run['id']}/cancel",
                              headers=headers(revision=run["revision"])))
    assert set(cancelled) == {"id", "state", "revision"} and cancelled["state"] == "cancelled"
    with SessionLocal() as db:
        assert db.scalar(select(func.count()).select_from(ProcessingResult).where(
            ProcessingResult.kind == "correction")) == 1
        rows = list(db.scalars(select(IdempotencyRecord).where(IdempotencyRecord.invalidated.is_(True))))
        assert rows and all(row.encrypted_body == b"" for row in rows)


def test_fenced_job_cannot_enter_storage_effect_and_maintenance_is_durable(project, actors):
    for failure in ("cancelled", "new_lease", "new_generation"):
        with SessionLocal.begin() as db:
            db.get(RuntimeState, 1).generation = 1
            queued = enqueue(db, kind="fixture", project_id=project["id"], actor_id=actors["admin"].id,
                             payload={}, idempotency_key=failure)
        with SessionLocal.begin() as db:
            job = claim(db)
            assert job["id"] == queued["id"]
        with SessionLocal.begin() as db:
            if failure == "cancelled":
                db.get(Job, job["id"]).state = "cancelled"
            elif failure == "new_lease":
                db.get(Job, job["id"]).lease_token = "other-worker"
            else:
                db.get(RuntimeState, 1).generation = 2
        attempted = []
        with SessionLocal() as db:
            db.info.update(job_id=job["id"], job_token=job["lease_token"])
            with pytest.raises(Problem):
                with storage_effect(db):
                    attempted.append("external_write")
        assert attempted == []
    with SessionLocal.begin() as db:
        db.get(RuntimeState, 1).generation = 1
        db.flush()
        now = utcnow()
        first = schedule_due(db, now=now)
        second = schedule_due(db, now=now)
        assert [job["id"] for job in first] == [job["id"] for job in second]
    for _ in KINDS:
        assert run_once("maintenance")
    with SessionLocal() as db:
        rows = list(db.scalars(select(Job).where(Job.kind.startswith("maintenance."))))
        assert len(rows) == len(KINDS) and all(row.state == "succeeded" for row in rows)


def test_model_unknown_result_can_be_reconciled_without_resending(client, project, headers, actors):
    with SessionLocal.begin() as db:
        row = ModelInvocation(project_id=project["id"], actor_id=actors["editor"].id,
            call_key="a" * 64, request_hash="b" * 64, provider="fixture-contract", model="fixture",
            purpose="summary", prompt_version="v1", policy_revision=1, state="unknown",
            created_at=utcnow() - timedelta(minutes=2))
        db.add(row)
        db.flush()
        invocation_id = row.id
    path = f"/v1/model-invocations/{invocation_id}/reconcile"
    body = {"outcome": "not_executed", "provider_reference": "manual-case-001"}
    assert client.post(path, headers=headers("editor", revision=1), json=body).status_code == 403
    fixed_headers = headers(revision=1)
    result = ok(client.post(path, headers=fixed_headers, json=body))
    assert ok(client.post(path, headers=fixed_headers, json=body)) == result
    assert result["state"] == "reconciled" and result["reconciliation"]["outcome"] == "not_executed"
    with SessionLocal() as db:
        assert db.get(ModelInvocation, invocation_id).call_key == "a" * 64
        assert db.scalar(select(func.count()).select_from(ModelInvocation)) == 1

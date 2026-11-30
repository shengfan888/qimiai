from fde.core.db import SessionLocal
from fde.plugins.models import AgentRun
from fde.processing.worker import run_once
from fde.requirements.models import Task
from sqlalchemy import select
from test_assets import commit, ok, verified_upload


def test_candidate_plugin_worker_confirmation_is_once_and_uncommitted_to_customer(client, headers, project):
    upload = verified_upload(client, headers, project["id"], "需要按月份导出订单金额，不包含已取消订单。".encode())
    version = ok(commit(client, headers, upload))
    run = ok(client.post("/v1/agent-runs", headers=headers("editor"), json={
        "project_id": project["id"], "version_ids": [version["id"]],
        "provider": "deterministic", "model": "fixture-v1"}))
    for _ in range(8):
        run_once()
        with SessionLocal() as db:
            if db.get(AgentRun, run["id"]).state == "review_required":
                break
    ready = ok(client.get(f"/v1/agent-runs/{run['id']}", headers=headers("editor")))
    assert ready["state"] == "review_required", ready
    assert ready["result_metadata"]["is_fixture"] is True
    candidate = ready["candidates"][0]
    body = {"candidate_index": 0, "title": candidate["title"], "description": candidate["description"]}
    request_headers = headers("admin", revision=ready["revision"])
    first = ok(client.post(f"/v1/agent-runs/{run['id']}/confirm", json=body, headers=request_headers))
    replay = ok(client.post(f"/v1/agent-runs/{run['id']}/confirm", json=body, headers=request_headers))
    assert replay == first
    with SessionLocal() as db:
        assert len(list(db.scalars(select(Task).where(Task.project_id == project["id"])))) == 1
    requirement = ok(client.get(f"/v1/requirements/{first['requirement_version_id']}", headers=headers()))
    assert requirement["state"] == "draft"
    assert client.get(f"/v1/portal/requirements/{first['requirement_version_id']}", headers=headers("customer")).status_code == 404

    # Explicit reprocessing produces a separate candidate, never a second business fact.
    rerun_headers = headers("editor")
    rerun = ok(client.post(f"/v1/agent-runs/{run['id']}/rerun", headers=rerun_headers,
                          json={"provider": "deterministic", "model": "fixture-v1"}))
    assert ok(client.post(f"/v1/agent-runs/{run['id']}/rerun", headers=rerun_headers,
                         json={"provider": "deterministic", "model": "fixture-v1"}))["id"] == rerun["id"]
    for _ in range(8):
        run_once()
        if ok(client.get(f"/v1/agent-runs/{rerun['id']}", headers=headers("editor")))["state"] == "review_required":
            break
    comparison = ok(client.get(f"/v1/agent-runs/{run['id']}/comparison",
                              params={"other_run_id": rerun["id"]}, headers=headers("editor")))
    assert comparison["same_processed_input"] and comparison["same_candidates"]
    assert comparison["right"]["result_metadata"]["rerun_of"] == run["id"]
    assert comparison["left"]["state"] == "confirmed"
    with SessionLocal() as db:
        assert len(list(db.scalars(select(Task).where(Task.project_id == project["id"])))) == 1

    failed = ok(client.post(f"/v1/agent-runs/{run['id']}/rerun", headers=headers("editor"),
                           json={"provider": "unconfigured", "model": "not-enabled"}))
    for _ in range(8):
        run_once()
        status = ok(client.get(f"/v1/agent-runs/{failed['id']}", headers=headers("editor")))
        if status["state"] == "failed":
            break
    assert status["state"] == "failed" and status["job"]["error_code"] == "model_provider_denied"
    assert client.get(f"/v1/agent-runs/{failed['id']}/comparison",
        params={"other_run_id": run["id"]}, headers=headers("editor")).status_code == 409

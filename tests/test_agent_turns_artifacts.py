"""Core history, retry and private provenance boundaries; no CLI or model calls."""
import json
import secrets
from datetime import timedelta

from fde.assets.models import Asset, AssetVersion
from fde.core.db import SessionLocal, new_id, utcnow
from fde.execution.models import AgentSession, AgentTurn
from fde.identity.models import Device
from fde.identity.service import digest
from fde.notifications.models import Outbox
from fde.notifications.service import visible
from sqlalchemy import func, select
from test_agent_sessions import ok, snapshot


def batch(sequence=1, *, messages=None, project_id=None, **changes):
    metadata = {key: value for key, value in snapshot(project_id=project_id).items()
                if key not in {"messages", "sync_sequence", "local_updated_at"}}
    return {"sync_sequence": sequence, "local_updated_at": "2026-11-30T12:00:00Z",
            "session": metadata if sequence == 1 else None,
            "messages": messages if messages is not None else [
                {"id": "m1", "role": "assistant", "text": "private draft"}], **changes}


def test_incremental_history_exceeds_snapshot_limit_with_bounded_pages(client, headers):
    identifier = new_id()
    path = f"/v1/agent-sessions/{identifier}/turns"
    # The accumulated conversation exceeds the legacy 8 MiB limit; each write is < 2 MiB.
    for sequence in range(1, 8):
        messages = [{"id": f"m{(sequence - 1) * 16 + index}", "role": "tool",
                     "text": "x" * 80_000} for index in range(16)]
        saved = ok(client.post(path, json=batch(sequence, messages=messages), headers=headers()))
    assert saved["session"]["message_count"] == 112 and saved["session"]["incremental"]
    assert "text" not in json.dumps(saved)
    first = ok(client.get(path, params={"limit": 17}, headers=headers()))
    second = ok(client.get(path, params={"after": first["next_cursor"], "limit": 17},
                           headers=headers()))
    assert [item["sequence"] for item in first["items"]] == list(range(1, 18))
    assert second["items"][0]["sequence"] == 18
    detail = ok(client.get(f"/v1/agent-sessions/{identifier}", params={"limit": 2}, headers=headers()))
    assert len(detail["messages"]) == 2 and detail["next_cursor"] == "2"
    legacy_detail = ok(client.get(f"/v1/agent-sessions/{identifier}", headers=headers()))
    assert len(legacy_detail["messages"]) == 112 and legacy_detail["next_cursor"] is None
    assert legacy_detail["messages"][-1]["id"] == "m111"
    with SessionLocal() as db:
        assert db.get(AgentSession, identifier).messages == []
        assert db.scalar(select(func.count()).select_from(AgentTurn).where(
            AgentTurn.session_id == identifier)) == 112
    blocked = client.put(f"/v1/agent-sessions/{identifier}/snapshot",
                         json=snapshot(sync_sequence=8), headers=headers())
    assert blocked.status_code == 409 and blocked.json()["code"] == "agent_incremental_required"


def test_stream_retries_conflicts_and_legacy_promotion(client, headers):
    identifier = new_id()
    root = f"/v1/agent-sessions/{identifier}"
    ok(client.put(root + "/snapshot", json=snapshot(), headers=headers()))
    legacy = ok(client.get(root + "/turns", headers=headers()))
    assert legacy["items"][0]["sequence"] == 1
    payload = batch(2, messages=[{"id": "m2", "role": "assistant", "text": "hello"}])
    sent = headers()
    first = ok(client.post(root + "/turns", json=payload, headers=sent))
    append = batch(3, messages=[{"id": "m2", "role": "assistant", "operation": "append",
                                 "text": " world", "final": True}])
    ok(client.post(root + "/turns", json=append, headers=headers()))
    assert ok(client.post(root + "/turns", json=payload, headers=sent)) == first
    # A new HTTP retry key still uses the durable sequence receipt, without reappending text.
    assert ok(client.post(root + "/turns", json=payload, headers=headers())) == first
    assert client.post(root + "/turns", json={**payload, "messages": []}, headers=headers()).status_code == 422
    collision = {**payload, "messages": [{"id": "m2", "role": "assistant", "text": "collision"}]}
    assert client.post(root + "/turns", json=collision, headers=headers()).status_code == 409
    for invalid in (batch(5), batch(4, messages=[{"id": "m2", "role": "assistant", "text": "short"}]),
                    batch(4, messages=[{"id": "m2", "role": "assistant", "text": "hello world!"}])):
        assert client.post(root + "/turns", json=invalid, headers=headers()).status_code == 409
    page = ok(client.get(root + "/turns", headers=headers()))
    assert [(item["id"], item["sequence"]) for item in page["items"]] == [("m1", 1), ("m2", 2)]
    assert page["items"][1]["text"] == "hello world" and page["items"][1]["final"]


def test_turn_owner_device_event_and_revocation_boundaries(client, headers, actors, project):
    identifier = new_id()
    path = f"/v1/agent-sessions/{identifier}/turns"
    sent = headers("editor")
    payload = batch(project_id=project["id"])
    ok(client.post(path, json=payload, headers=sent))
    for name in ("admin", "viewer"):
        assert client.get(path, headers=headers(name)).status_code == 404
        assert client.post(path, json=batch(2), headers=headers(name)).status_code == 404
    token = secrets.token_urlsafe(32)
    with SessionLocal.begin() as db:
        db.add(Device(principal_id=actors["editor"].id, name="other-device", token_hash=digest(token),
                      expires_at=utcnow() + timedelta(days=1)))
        event = db.scalar(select(Outbox).where(Outbox.envelope["object_id"].astext == identifier))
        assert event.envelope["audience"] == "private"
        assert event.envelope["participants"] == [actors["editor"].id]
        assert "private draft" not in json.dumps(event.envelope)
        assert visible(db, actors["editor"], event.envelope)
        assert not visible(db, actors["admin"], event.envelope)
        assert not visible(db, actors["viewer"], event.envelope)
    other_device = {**sent, "Authorization": f"Bearer {token}"}
    assert client.get(path, headers=other_device).status_code == 200
    assert client.post(path, json=payload, headers=other_device).status_code == 403
    ok(client.put(f"/v1/projects/{project['id']}/members/{actors['editor'].id}",
                  headers=headers(revision=project["revision"]), json={"role": "editor", "active": False}))
    assert client.get(path, headers=headers("editor")).status_code == 403
    assert client.post(path, json=payload, headers=sent).status_code == 403


def _asset(owner_id, project_id):
    with SessionLocal.begin() as db:
        identifier = new_id()
        row = Asset(id=identifier, project_id=project_id, scope_key=identifier, filename="plan.txt",
            path="plan.txt", path_key="plan.txt", audience="private", owner_id=owner_id,
            participants=[], status="active")
        db.add(row)
        version = AssetVersion(asset_id=identifier, project_id=project_id, sha256="a" * 64,
            size=4, storage_key="test/private-plan", filename="plan.txt", media_type="text/plain")
        db.add(version)
        db.flush()
        row.current_version_id = version.id
        return version.id


def test_artifact_private_provenance_editing_and_live_asset_guards(client, headers, actors, project):
    identifier = new_id()
    ok(client.post(f"/v1/agent-sessions/{identifier}/turns", headers=headers("editor"),
                   json=batch(project_id=project["id"])))
    version = _asset(actors["editor"].id, project["id"])
    payload = {"session_id": identifier, "message_id": "m1", "title": "交接方案", "kind": "document",
               "asset_version_id": version, "content": "需要架构师核对的假设"}
    sent = headers("editor")
    card = ok(client.post("/v1/artifacts", json=payload, headers=sent))
    assert card["audience"] == "private" and card["project_id"] == project["id"]
    path = f"/v1/artifacts/{card['id']}"
    for name in ("admin", "viewer"):
        assert client.get(path, headers=headers(name)).status_code == 404
        assert ok(client.get("/v1/artifacts", headers=headers(name)))["items"] == []
    source = ok(client.get(path + "/source", headers=headers("editor")))
    assert source["message"]["text"] == "private draft" and source["session"]["id"] == identifier
    edited = ok(client.patch(path, headers=headers("editor", revision=card["revision"]),
                            json={"title": "架构交接", "content": "已人工修订"}))
    assert edited["content"] == "已人工修订" and edited["message_id"] == "m1"
    assert client.patch(path, headers=headers("editor", revision=card["revision"]),
                        json={"content": "stale"}).status_code == 409
    for changes, status in (({"message_id": "missing"}, 404),
                            ({"project_id": new_id()}, 409),
                            ({"preview_url": "javascript:alert(1)"}, 422),
                            ({"preview_url": "https://127.0.0.1/secret"}, 422),
                            ({"asset_version_id": _asset(actors["admin"].id, project["id"])}, 403),
                            ({"asset_version_id": _asset(actors["editor"].id, None)}, 409)):
        response = client.post("/v1/artifacts", json={**payload, **changes}, headers=headers("editor"))
        assert response.status_code == status, response.text
    with SessionLocal.begin() as db:
        db.get(AssetVersion, version).deleted_at = utcnow()
    assert client.get(path, headers=headers("editor")).status_code == 410
    assert client.post("/v1/artifacts", json=payload, headers=sent).status_code == 410
    assert ok(client.get("/v1/artifacts", headers=headers("editor")))["items"] == []

import secrets
from datetime import timedelta

from fde.core.db import SessionLocal, new_id, utcnow
from fde.execution.models import AgentSession
from fde.identity.models import Device
from fde.identity.service import digest


def snapshot(**changes):
    return {"sync_sequence": 1, "title": "本机会话", "agent": "codex", "workspace_label": "项目目录",
            "project_id": None, "state": "stopped", "archived": False, "role_name": "资料整理",
            "model": None, "effort": None, "local_updated_at": "2026-11-30T12:00:00Z",
            "messages": [{"id": "m1", "role": "user", "text": "整理会议记录", "created_at": None}],
            **changes}


def ok(response):
    assert response.status_code == 200, response.text
    return response.json()


def test_snapshot_retries_are_private_and_source_device_bound(client, headers, actors):
    identifier = new_id()
    path = f"/v1/agent-sessions/{identifier}/snapshot"
    payload = snapshot()
    request_headers = headers()
    first = ok(client.put(path, json=payload, headers=request_headers))
    assert first["message_count"] == 1 and first["model"] is None and "messages" not in first
    assert ok(client.put(path, json=payload, headers=request_headers)) == first
    assert ok(client.put(path, json=payload, headers=headers())) == first
    detail = ok(client.get(f"/v1/agent-sessions/{identifier}", headers=headers(admin_session=True)))
    assert detail["messages"] == payload["messages"]
    for name in ("editor", "viewer"):
        assert client.get(f"/v1/agent-sessions/{identifier}", headers=headers(name)).status_code == 404
        assert ok(client.get("/v1/agent-sessions", headers=headers(name)))["items"] == []
    assert client.put(path, json=payload, headers=headers(admin_session=True)).status_code == 403
    token = secrets.token_urlsafe(32)
    with SessionLocal.begin() as db:
        db.add(Device(principal_id=actors["admin"].id, name="second-device", token_hash=digest(token),
                      expires_at=utcnow() + timedelta(days=1)))
    # The same principal + same mutation key on another device must not replay a cached write.
    other_device = {**request_headers, "Authorization": f"Bearer {token}"}
    response = client.put(path, json=payload, headers=other_device)
    assert response.status_code == 403 and response.json()["code"] == "agent_source_device_required"


def test_monotonic_snapshots_preserve_history_and_reject_conflicting_sequence(client, headers):
    identifier = new_id()
    path = f"/v1/agent-sessions/{identifier}/snapshot"
    initial = snapshot()
    ok(client.put(path, json=initial, headers=headers()))
    newer = snapshot(sync_sequence=2, title="已更新", messages=initial["messages"] + [
        {"id": "m2", "role": "assistant", "text": "摘要", "created_at": None}])
    current = ok(client.put(path, json=newer, headers=headers()))
    assert current["revision"] == 2 and current["message_count"] == 2
    assert ok(client.put(path, json=initial, headers=headers())) == current
    collision = client.put(path, json={**newer, "title": "另一个载荷"}, headers=headers())
    assert collision.status_code == 409 and collision.json()["code"] == "agent_snapshot_conflict"
    shortened = client.put(path, json=snapshot(sync_sequence=3), headers=headers())
    assert shortened.status_code == 409 and shortened.json()["code"] == "agent_history_truncated"
    detail = ok(client.get(f"/v1/agent-sessions/{identifier}", headers=headers()))
    assert detail["messages"] == newer["messages"]
    duplicate = {**newer, "sync_sequence": 3, "messages": [initial["messages"][0]] * 2}
    assert client.put(path, json=duplicate, headers=headers()).status_code == 422


def test_project_revocation_applies_to_read_update_and_replay(client, headers, actors, project):
    identifier = new_id()
    path = f"/v1/agent-sessions/{identifier}/snapshot"
    payload = snapshot(project_id=project["id"])
    sent = headers("editor")
    ok(client.put(path, json=payload, headers=sent))
    assert len(ok(client.get("/v1/agent-sessions", headers=headers("editor")))["items"]) == 1
    # Even an administrator cannot read another owner's private dialogue.
    assert client.get(f"/v1/agent-sessions/{identifier}", headers=headers()).status_code == 404
    ok(client.put(f"/v1/projects/{project['id']}/members/{actors['editor'].id}",
                  headers=headers(revision=project["revision"]), json={"role": "editor", "active": False}))
    assert ok(client.get("/v1/agent-sessions", headers=headers("editor")))["items"] == []
    assert client.get(f"/v1/agent-sessions/{identifier}", headers=headers("editor")).status_code == 403
    assert client.put(path, json=payload, headers=sent).status_code == 403
    detach = client.put(path, json=snapshot(sync_sequence=2), headers=headers("editor"))
    assert detach.status_code == 403


def test_summary_pagination_archives_and_bounded_large_snapshot(client, headers):
    ids = [new_id() for _ in range(3)]
    for index, identifier in enumerate(ids):
        ok(client.put(f"/v1/agent-sessions/{identifier}/snapshot", headers=headers(),
                      json=snapshot(archived=index == 1)))
    page = ok(client.get("/v1/agent-sessions", headers=headers(), params={"limit": 1}))
    assert [row["id"] for row in page["items"]] == [ids[2]]
    next_page = ok(client.get("/v1/agent-sessions", headers=headers(),
                              params={"limit": 1, "after": page["next_cursor"]}))
    assert [row["id"] for row in next_page["items"]] == [ids[0]]
    assert next_page["next_cursor"] is None
    assert len(ok(client.get("/v1/agent-sessions?include_archived=true", headers=headers()))["items"]) == 3
    # A real local conversation may exceed the ordinary 2 MiB JSON request limit.
    large = snapshot(messages=[{"id": f"large-{n}", "role": "tool", "text": "x" * 100_000}
                               for n in range(22)])
    identifier = new_id()
    ok(client.put(f"/v1/agent-sessions/{identifier}/snapshot", json=large, headers=headers()))
    with SessionLocal() as db:
        saved = db.get(AgentSession, identifier)
        assert saved.message_count == 22 and len(saved.messages[0]["text"]) == 100_000

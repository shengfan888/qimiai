"""Focused lazy-loading, access, revision, and human-confirmation boundaries."""
import secrets

from fde.core.db import SessionLocal
from fde.identity.service import create_session
from fde.personas.builtins import BUILTINS


def ok(response):
    assert response.status_code == 200, response.text
    return response.json()


def persona_payload(**changes):
    return {"name": "我的角色", "core_charter": "先核对真实需求",
            "workflow_rules": ["区分事实与假设"], "playbook_markdown": "私有长方法论",
            **changes}


def browser_headers(actor, *, revision=None):
    with SessionLocal.begin() as db:
        _, token, csrf = create_session(db, actor.id, "internal")
    return {"Cookie": f"fde_internal={token}", "X-CSRF-Token": csrf,
            "Origin": "http://localhost:5173", "Idempotency-Key": secrets.token_hex(16),
            **({"If-Match": str(revision)} if revision is not None else {})}


def test_persona_summaries_are_lazy_and_private_even_from_admin(client, headers):
    builtin = ok(client.get("/v1/personas?scope=builtin", headers=headers()))["items"]
    assert {item["id"] for item in builtin} == set(BUILTINS)
    assert len(builtin) == 6
    assert all(not {"core_charter", "workflow_rules", "playbook_markdown"} & item.keys()
               for item in builtin)
    assert ok(client.get("/v1/personas/builtin-architect", headers=headers()))["playbook_markdown"]
    created_headers = headers("editor")
    own = ok(client.post("/v1/personas", json=persona_payload(), headers=created_headers))
    assert ok(client.post("/v1/personas", json=persona_payload(), headers=created_headers)) == own
    path = f"/v1/personas/{own['id']}"
    assert client.get(path, headers=headers()).status_code == 404
    assert client.patch(path, json={"name": "越权"}, headers=headers(revision=1)).status_code == 404
    assert ok(client.get("/v1/personas?scope=private", headers=headers()))["items"] == []
    assert ok(client.get(path, headers=headers("editor")))["playbook_markdown"] == "私有长方法论"
    assert client.patch(path, json={"name": "新名字"}, headers=headers("editor")).status_code == 428
    changed = ok(client.patch(path, json={"name": "新名字"}, headers=headers("editor", revision=1)))
    assert changed["revision"] == 2
    assert client.patch(path, json={"name": "冲突"}, headers=headers("editor", revision=1)).status_code == 409
    assert client.patch(path, json={"scope": "team"}, headers=headers("editor", revision=2)).status_code == 422
    assert client.patch("/v1/personas/builtin-architect", json={"name": "篡改内置"},
                        headers=headers(revision=1)).status_code == 409


def test_shared_persona_permissions_recheck_replay(client, headers, actors, project):
    payload = persona_payload(scope="project", project_id=project["id"])
    sent = headers("editor")
    shared = ok(client.post("/v1/personas", json=payload, headers=sent))
    path = f"/v1/personas/{shared['id']}"
    assert ok(client.get(path, headers=headers("viewer")))["scope"] == "project"
    assert client.patch(path, json={"name": "无写权限"},
                        headers=headers("viewer", revision=1)).status_code == 403
    ok(client.put(f"/v1/projects/{project['id']}/members/{actors['editor'].id}",
                  json={"role": "editor", "active": False},
                  headers=headers(revision=project["revision"])))
    assert client.get(path, headers=headers("editor")).status_code == 403
    assert client.post("/v1/personas", json=payload, headers=sent).status_code == 403
    assert ok(client.get("/v1/personas?scope=project", headers=headers("editor")))["items"] == []


def test_team_persona_mutations_need_current_admin_reauthentication(client, headers):
    payload = persona_payload(scope="team")
    assert client.post("/v1/personas", json=payload, headers=headers()).status_code == 403
    assert client.post("/v1/personas", json=payload, headers=headers("editor")).status_code == 403
    sent = headers(admin_session=True)
    shared = ok(client.post("/v1/personas", json=payload, headers=sent))
    assert ok(client.get(f"/v1/personas/{shared['id']}", headers=headers("viewer")))["scope"] == "team"
    # The same principal's device may not replay the browser's team write.
    device_replay = headers(**{"Idempotency-Key": sent["Idempotency-Key"]})
    assert client.post("/v1/personas", json=payload, headers=device_replay).status_code == 403
    ok(client.post("/v1/auth/admin/lock", headers=headers(admin_session=True)))
    replay = client.post("/v1/personas", json=payload, headers=sent)
    assert replay.status_code == 403 and replay.json()["code"] == "admin_reauthentication_required"


def test_brief_device_proposals_require_browser_confirmation_even_on_replay(client, headers, actors, project):
    path = f"/v1/projects/{project['id']}/brief"
    assert ok(client.get(path, headers=headers("viewer")))["revision"] == 0
    payload = {"base_revision": 0, "content": {"goal": "完成可验证交付", "next_actions": ["对齐验收"]}}
    sent = headers("editor")
    proposal = ok(client.post(path + "/proposals", json=payload, headers=sent))
    assert proposal["source"] == "device" and proposal["state"] == "pending"
    assert proposal["source_device_id"] == actors["editor"].device_id
    assert ok(client.post(path + "/proposals", json=payload, headers=sent)) == proposal
    assert ok(client.get(path, headers=headers()))["revision"] == 0
    assert client.post(path + "/proposals", json={**payload, "source": "human"},
                       headers=headers("editor")).status_code == 403
    assert client.put(path, json=payload["content"], headers=headers("editor", revision=0)).status_code == 403
    decision = path + f"/proposals/{proposal['id']}/decision"
    assert client.post(decision, json={"decision": "accept"},
                       headers=headers("editor", revision=1)).status_code == 403
    viewer = browser_headers(actors["viewer"], revision=1)
    assert client.post(decision, json={"decision": "accept"}, headers=viewer).status_code == 403
    human = browser_headers(actors["editor"], revision=1)
    accepted = ok(client.post(decision, json={"decision": "accept"}, headers=human))
    assert accepted["state"] == "accepted" and accepted["applied_revision"] == 1
    assert accepted["decided_by"] == actors["editor"].id
    assert ok(client.post(decision, json={"decision": "accept"}, headers=human)) == accepted
    device_replay = headers("editor", revision=1, **{"Idempotency-Key": human["Idempotency-Key"]})
    denied = client.post(decision, json={"decision": "accept"}, headers=device_replay)
    assert denied.status_code == 403 and denied.json()["code"] == "browser_session_required"
    current = ok(client.get(path, headers=headers("viewer")))
    assert current["goal"] == payload["content"]["goal"]
    assert current["revision"] == 1 and current["accepted_proposal_id"] == proposal["id"]


def test_brief_stale_proposals_never_overwrite_and_content_is_bounded(client, headers, actors, project):
    path = f"/v1/projects/{project['id']}/brief"
    proposal = ok(client.post(path + "/proposals", headers=headers("editor"),
        json={"base_revision": 0, "content": {"goal": "过时建议"}}))
    human = browser_headers(actors["editor"], revision=0)
    updated = ok(client.put(path, json={"goal": "人工最新决定"}, headers=human))
    assert updated["revision"] == 1
    decision = path + f"/proposals/{proposal['id']}/decision"
    conflict = client.post(decision, json={"decision": "accept"},
                           headers=browser_headers(actors["editor"], revision=1))
    assert conflict.status_code == 409 and conflict.json()["current_revision"] == 1
    assert ok(client.get(path, headers=headers()))["goal"] == "人工最新决定"
    rejected = ok(client.post(decision, json={"decision": "reject"},
                              headers=browser_headers(actors["editor"], revision=1)))
    assert rejected["state"] == "rejected" and rejected["applied_revision"] is None
    assert client.put(path, json={"goal": "冲突覆盖"},
                      headers=browser_headers(actors["editor"], revision=0)).status_code == 409
    assert client.put(path, json={"goal": "x" * 600, "constraints": ["x" * 300] * 7},
                      headers=browser_headers(actors["editor"], revision=1)).status_code == 422
    assert client.post(path + "/proposals", headers=headers("viewer"),
                       json={"base_revision": 1, "content": {"goal": "无权限"}}).status_code == 403
    other = ok(client.post("/v1/projects", headers=headers(), json={
        "name": "另一个项目", "customer_org_id": project["customer_org_id"]}))
    assert client.get(f"/v1/projects/{other['id']}/brief", headers=headers("editor")).status_code == 403
    mismatch = f"/v1/projects/{other['id']}/brief/proposals/{proposal['id']}/decision"
    assert client.post(mismatch, json={"decision": "accept"},
                       headers=headers(admin_session=True, revision=2)).status_code == 404

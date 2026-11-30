import hashlib

from fde.assets.models import Asset, AssetAssociation, AssetVersion
from fde.core.db import SessionLocal
from sqlalchemy import select


def ok(response):
    assert response.status_code == 200, response.text
    return response.json()


def source(owner_id, filename="source.txt", *, asset_id=None):
    content = filename.encode()
    with SessionLocal.begin() as db:
        asset = db.get(Asset, asset_id) if asset_id else Asset(
            owner_id=owner_id, scope_key=f"private:{owner_id}", audience="private",
            filename=filename, path=filename, path_key=filename)
        db.add(asset)
        db.flush()
        version = AssetVersion(asset_id=asset.id, sha256=hashlib.sha256(content).hexdigest(),
                               size=len(content), storage_key="test-only-not-downloaded",
                               filename=filename, media_type="text/plain")
        db.add(version)
        db.flush()
        asset.current_version_id = version.id
        return {"id": version.id, "asset_id": asset.id, "sha256": version.sha256, "size": version.size}


def imported(client, headers, version, *, name="editor"):
    return ok(client.post("/v1/inbox", headers=headers(name), json={
        "title": "Meeting source", "source_kind": "manual_upload", "asset_version_id": version["id"],
        "metadata": {"note": "Original note", "capture_id": "browser-capture-1", "capture_mode": "audio"}}))


def assigned(client, headers, item, project_id, *, name="editor"):
    return ok(client.post(f"/v1/inbox/{item['id']}/assign", headers=headers(name, revision=item["revision"]),
                          json={"project_id": project_id}))


def associations(asset_id):
    with SessionLocal() as db:
        return set(db.scalars(select(AssetAssociation.project_id).where(AssetAssociation.asset_id == asset_id)))


def another_project(client, headers, project):
    return ok(client.post("/v1/projects", headers=headers(), json={
        "name": "Another project", "customer_org_id": project["customer_org_id"]}))


def test_private_edit_preserves_source_and_deduplicates_import(client, headers, actors):
    version = source(actors["editor"].id)
    item = imported(client, headers, version)
    endpoint = f"/v1/inbox/{item['id']}"
    assert client.patch(endpoint, headers=headers("admin", revision=item["revision"]),
                        json={"note": "Not mine"}).status_code == 403
    assert client.patch(endpoint, headers=headers("editor"), json={"note": "Missing revision"}).status_code == 428
    edited = ok(client.patch(endpoint, headers=headers("editor", revision=item["revision"]),
                             json={"title": "Edited title", "note": "Edited note", "source_reference": "meeting"}))
    assert edited["revision"] == item["revision"] + 1
    assert edited["metadata"]["note"] == "Edited note"
    assert edited["metadata"]["capture_id"] == "browser-capture-1"
    assert edited["metadata"]["edit_history"][-1]["note"] == "Original note"
    assert edited["asset_version_id"] == version["id"]
    assert edited["continuous_capture"] is False
    assert client.patch(endpoint, headers=headers("editor", revision=item["revision"]),
                        json={"note": "Stale edit"}).status_code == 409
    assert client.patch(endpoint, headers=headers("editor", revision=edited["revision"]),
                        json={"title": None}).status_code == 422
    assert client.patch(endpoint, headers=headers("editor", revision=edited["revision"]),
                        json={"asset_version_id": "replacement"}).status_code == 422
    duplicate = imported(client, headers, version)
    assert duplicate["id"] == item["id"]
    assert duplicate["metadata"]["note"] == "Edited note"
    with SessionLocal() as db:
        original = db.get(AssetVersion, version["id"])
        assert original.sha256 == version["sha256"]
        assert db.get(Asset, version["asset_id"]).audience == "private"


def test_assign_reassign_and_unassign_real_private_assets(client, headers, actors, project):
    version = source(actors["editor"].id)
    item = imported(client, headers, version)
    item = assigned(client, headers, item, project["id"])
    assert item["project_ids"] == [project["id"]]
    assert associations(version["asset_id"]) == {project["id"]}
    other = another_project(client, headers, project)
    denied = client.post(f"/v1/inbox/{item['id']}/assign", headers=headers("editor", revision=item["revision"]),
                         json={"project_id": other["id"]})
    assert denied.status_code == 403
    assert associations(version["asset_id"]) == {project["id"]}
    ok(client.put(f"/v1/projects/{other['id']}/members/{actors['editor'].id}",
                  headers=headers(revision=other["revision"]), json={"role": "editor"}))
    item = assigned(client, headers, item, other["id"])
    assert item["project_ids"] == [other["id"]]
    assert associations(version["asset_id"]) == {other["id"]}
    for name in ("admin", "viewer"):
        assert client.get(f"/v1/assets/{version['asset_id']}", headers=headers(name)).status_code == 403
    item = assigned(client, headers, item, None)
    assert item["project_ids"] == [] and item["state"] == "unassigned"
    assert associations(version["asset_id"]) == set()
    with SessionLocal() as db:
        assert db.get(Asset, version["asset_id"]).project_id is None
        assert db.get(AssetVersion, version["id"]).project_id is None


def test_assignment_preserves_other_sources_and_explicit_cross_project_choice(client, headers, actors, project):
    first = source(actors["admin"].id)
    second = source(actors["admin"].id, "source-v2.txt", asset_id=first["asset_id"])
    one = assigned(client, headers, imported(client, headers, first, name="admin"), project["id"], name="admin")
    two = assigned(client, headers, imported(client, headers, second, name="admin"), project["id"], name="admin")
    assigned(client, headers, one, None, name="admin")
    assert associations(first["asset_id"]) == {project["id"]}
    other = another_project(client, headers, project)
    candidate = ok(client.post(f"/v1/inbox/{two['id']}/candidates", headers=headers(revision=two["revision"]),
                               json={"project_id": other["id"], "classification": "cross_project"}))
    confirmed = ok(client.post(f"/v1/inbox/{two['id']}/candidates/{candidate['id']}/confirm",
                               headers=headers(revision=candidate["item_revision"])))
    rejected = client.post(f"/v1/inbox/{two['id']}/assign", headers=headers(revision=confirmed["item_revision"]),
                           json={"project_id": None})
    assert rejected.status_code == 409
    assert rejected.json()["code"] == "inbox_cross_project_assignment"
    assert associations(first["asset_id"]) == {project["id"], other["id"]}


def test_native_stop_creates_one_inbox_and_late_tracks_follow_attribution(client, headers, actors, project):
    capture = ok(client.post("/v1/capture/sessions", headers=headers("editor"), json={
        "label": "Meeting recording", "utc_origin": "2026-11-28T12:00:00Z", "monotonic_origin_ns": 1}))
    versions, segments = [], []
    for kind in ("screen", "microphone"):
        track = ok(client.post(f"/v1/capture/sessions/{capture['id']}/tracks", headers=headers("editor"), json={
            "source_kind": kind, "source_reference": kind, "encoding": {}, "timescale": 1000000000}))
        version = source(actors["editor"].id, f"{kind}.bin")
        versions.append(version)
        segments.append(ok(client.post(f"/v1/capture/sessions/{capture['id']}/tracks/{track['id']}/segments",
            headers=headers("editor"), json={"sequence": 0, "start_ns": 0, "end_ns": 1000000000,
            "sha256": version["sha256"], "size": version["size"], "encoding": {}, "local_durable": True})))
    ok(client.post(f"/v1/capture/segments/{segments[0]['id']}/cloud-confirm",
                   headers=headers("editor", revision=segments[0]["revision"]), json={"version_id": versions[0]["id"]}))
    assert ok(client.get("/v1/inbox", headers=headers("editor")))["items"] == []
    stop_endpoint = f"/v1/capture/sessions/{capture['id']}/stop"
    stopped = ok(client.post(stop_endpoint, headers=headers("editor", revision=capture["revision"]), json={"reason": "user"}))
    repeated = ok(client.post(stop_endpoint, headers=headers("editor", revision=stopped["revision"]), json={"reason": "user"}))
    assert repeated["revision"] == stopped["revision"]
    items = ok(client.get("/v1/inbox", headers=headers("editor")))["items"]
    assert len(items) == 1
    item = items[0]
    assert item["continuous_capture"] is True and item["metadata"]["capture_mode"] == "screen"
    duplicate = ok(client.post("/v1/inbox", headers=headers("editor"), json={
        "title": "Old native client follow-up", "source_kind": "capture", "capture_session_id": capture["id"]}))
    assert duplicate["id"] == item["id"]
    item = assigned(client, headers, item, project["id"])
    assert associations(versions[0]["asset_id"]) == {project["id"]}
    assert associations(versions[1]["asset_id"]) == set()
    ok(client.post(f"/v1/capture/segments/{segments[1]['id']}/cloud-confirm",
                   headers=headers("editor", revision=segments[1]["revision"]), json={"version_id": versions[1]["id"]}))
    item = ok(client.get(f"/v1/inbox/{item['id']}", headers=headers("editor")))
    assert item["completeness"] == "complete"
    assert associations(versions[1]["asset_id"]) == {project["id"]}
    assert len(ok(client.get("/v1/inbox", headers=headers("editor")))["items"]) == 1
    assigned(client, headers, item, None)
    assert all(not associations(version["asset_id"]) for version in versions)


def test_recent_pagination_keeps_default_cursor_order_and_owner_isolation(client, headers):
    items = [ok(client.post("/v1/inbox", headers=headers("editor"), json={
        "title": f"Note {index}", "source_kind": "manual_chat"})) for index in range(3)]
    ok(client.post("/v1/inbox", headers=headers("admin"), json={"title": "Other owner", "source_kind": "manual_chat"}))
    oldest = ok(client.get("/v1/inbox", headers=headers("editor"), params={"limit": 1}))
    assert oldest["items"][0]["id"] == items[0]["id"]
    recent = ok(client.get("/v1/inbox", headers=headers("editor"), params={"order": "recent", "limit": 1}))
    assert recent["items"][0]["id"] == items[2]["id"]
    remaining = ok(client.get("/v1/inbox", headers=headers("editor"), params={"order": "recent", "after": recent["next_cursor"]}))
    assert [item["id"] for item in remaining["items"]] == [items[1]["id"], items[0]["id"]]
    assert remaining["next_cursor"] is None

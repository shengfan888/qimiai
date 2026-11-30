import hashlib

from fde.assets.models import Asset, AssetVersion
from fde.core.db import SessionLocal
from fde.ingestion.models import ProcessingResult
from sqlalchemy import select


def ok(response):
    assert response.status_code == 200, response.text
    return response.json()


def note(client, headers, title="会议笔记"):
    return ok(client.post("/v1/materials", headers=headers("editor"),
        json={"kind": "note", "title": title, "text": "先采集，之后归项目"}))


def uploaded(owner_id, *, media_type="text/plain"):
    with SessionLocal.begin() as db:
        asset = Asset(owner_id=owner_id, scope_key=f"private:{owner_id}", audience="private",
            filename="original.txt", path="original.txt", path_key="original.txt")
        db.add(asset)
        db.flush()
        version = AssetVersion(asset_id=asset.id, sha256=hashlib.sha256(b"original").hexdigest(),
            size=8, storage_key="test-only-not-downloaded", filename=asset.filename, media_type=media_type)
        db.add(version)
        db.flush()
        asset.current_version_id = version.id
        return asset.id, version.id


def test_note_edit_and_atomic_batch_assignment_do_not_share(client, headers, project):
    one, two = note(client, headers), note(client, headers, "另一条")
    edited = ok(client.patch(f"/v1/materials/{one['id']}", headers=headers("editor", revision=one["revision"]),
        json={"note": "已核对的纪要"}))
    assert edited["text"] == "已核对的纪要"
    payload = {"project_id": project["id"], "items": [
        {"material_id": one["id"], "revision": edited["revision"]},
        {"material_id": two["id"], "revision": 999}]}
    assert client.post("/v1/materials/assign", headers=headers("editor"), json=payload).status_code == 409
    assert ok(client.get(f"/v1/materials/{one['id']}", headers=headers("editor")))["project_ids"] == []
    payload["items"][1]["revision"] = two["revision"]
    request_headers = headers("editor")
    assigned = ok(client.post("/v1/materials/assign", headers=request_headers, json=payload))
    replay = client.post("/v1/materials/assign", headers=request_headers, json=payload)
    assert replay.headers["Idempotency-Replayed"] == "true"
    assert ok(replay) == assigned
    assert all(item["project_ids"] == [project["id"]] and item["visibility"] == "private" for item in assigned["items"])
    assert ok(client.get("/v1/materials", headers=headers("admin"), params={"project_id": project["id"]}))["items"] == []
    assert ok(client.get("/v1/materials", headers=headers("editor"), params={"unassigned": True}))["items"] == []


def test_unified_library_deduplicates_and_paginates_with_current_permissions(client, headers, actors):
    asset_id, version_id = uploaded(actors["editor"].id)
    unclaimed = ok(client.get("/v1/materials", headers=headers("editor")))["items"]
    assert [item["id"] for item in unclaimed] == [f"asset:{asset_id}"]
    imported = ok(client.post("/v1/materials", headers=headers("editor"), json={
        "kind": "file", "title": "会议资料", "asset_version_id": version_id}))
    first_note = note(client, headers)
    page = ok(client.get("/v1/materials", headers=headers("editor"), params={"limit": 1}))
    assert page["items"][0]["id"] == first_note["id"]
    next_page = ok(client.get("/v1/materials", headers=headers("editor"), params={"after": page["next_cursor"]}))
    assert [item["id"] for item in next_page["items"]] == [imported["id"]]
    assert next_page["next_cursor"] is None
    assert client.get(f"/v1/materials/{imported['id']}", headers=headers("admin")).status_code == 403
    # The internal API rejects a portal cookie before resolving an internal actor.
    assert client.get("/v1/materials", headers=headers("customer")).status_code == 401
    assert client.post("/v1/materials", headers=headers("editor"), json={
        "kind": "link", "title": "bad", "source_reference": "file:///private/local"}).status_code == 422
    with SessionLocal.begin() as db:
        db.get(Asset, asset_id).status = "deleted"
    visible = ok(client.get("/v1/materials", headers=headers("editor")))["items"]
    assert [item["id"] for item in visible] == [first_note["id"]]


def test_imported_kind_filters_follow_original_media_type(client, headers, actors):
    _, audio_id = uploaded(actors["editor"].id, media_type="audio/wav")
    imported = ok(client.post("/v1/materials", headers=headers("editor"), json={
        "kind": "file", "title": "音频文件", "asset_version_id": audio_id}))
    assert imported["kind"] == "audio"
    audio = ok(client.get("/v1/materials", headers=headers("editor"), params={"kind": "audio"}))["items"]
    assert [item["id"] for item in audio] == [imported["id"]]
    assert ok(client.get("/v1/materials", headers=headers("editor"), params={"kind": "file"}))["items"] == []


def test_explicit_team_copy_keeps_private_original_and_does_not_publish(client, headers, actors, project, monkeypatch):
    copied = []
    monkeypatch.setattr("fde.assets.service._copy_verified", lambda *args: copied.append(args[1:]))
    asset_id, version_id = uploaded(actors["editor"].id)
    imported = ok(client.post("/v1/materials", headers=headers("editor"), json={
        "kind": "file", "title": "私人原件", "asset_version_id": version_id}))
    request_headers = headers("editor")
    payload = {"project_id": project["id"], "asset_version_id": version_id, "visibility": "team"}
    endpoint = f"/v1/materials/{imported['id']}/share"
    shared = ok(client.post(endpoint, headers=request_headers, json=payload))
    assert ok(client.post(endpoint, headers=request_headers, json=payload)) == shared
    assert len(copied) == 1
    assert shared["visibility"] == "team" and shared["customer_publication"] == "requires_release"
    assert ok(client.get(f"/v1/materials/{shared['id']}", headers=headers("viewer")))["id"] == shared["id"]
    assert client.get(f"/v1/materials/{imported['id']}", headers=headers("viewer")).status_code == 403
    assert client.get(f"/v1/portal/assets/versions/{shared['asset_version_id']}/download", headers=headers("customer")).status_code in {403, 404}
    with SessionLocal() as db:
        assert db.get(Asset, asset_id).audience == "private"
        assert len(db.scalars(select(Asset)).all()) == 2


def test_evidence_pages_keep_original_anchor_and_detect_selection_changes(client, headers, actors):
    asset_id, version_id = uploaded(actors["editor"].id)
    with SessionLocal.begin() as db:
        row = ProcessingResult(version_id=version_id, owner_id=actors["editor"].id, audience="private",
            kind="parse", status="succeeded", processor_version="test",
            spans=[{"text": f"第{i}行", "location": {"kind": "text", "line": i}} for i in range(1, 4)])
        db.add(row)
        db.flush()
        result_id = row.id
    endpoint = f"/v1/materials/asset:{asset_id}/evidence"
    first = ok(client.get(endpoint, headers=headers("editor"), params={"limit": 2}))
    assert first["result_id"] == result_id and first["next_offset"] == 2
    last = ok(client.get(endpoint, headers=headers("editor"), params={"offset": 2, "result_id": result_id}))
    assert last["spans"][0]["location"]["line"] == 3
    with SessionLocal.begin() as db:
        db.get(ProcessingResult, result_id).status = "invalidated"
    assert client.get(endpoint, headers=headers("editor"), params={"offset": 2, "result_id": result_id}).status_code == 409

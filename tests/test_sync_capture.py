import hashlib
from datetime import timedelta

from fde.assets.models import Asset, AssetVersion
from fde.core.db import SessionLocal, utcnow
from fde.sync.models import Change
from fde.sync.service import prune_changes, record_change
from sqlalchemy import select


def ok(response):
    assert response.status_code == 200, response.text
    return response.json()


def test_single_writer_baseline_and_expired_cursor(client, headers, project):
    body = {"project_id": project["id"], "root_fingerprint": "volume-inode-123456789", "writer_id": "fde-agent"}
    root = ok(client.post("/v1/sync/roots", headers=headers("editor"), json=body))
    assert client.post("/v1/sync/roots", headers=headers("editor"), json=body).status_code == 409
    with SessionLocal.begin() as db:
        record_change(db, project["id"], "00000000-0000-0000-0000-000000000001", "deleted", {"path": "gone.txt", "tombstone": True})
    baseline = ok(client.post(f"/v1/sync/roots/{root['id']}/baseline", headers=headers("editor", revision=root["revision"])))
    assert baseline["cursor"] == 1
    acknowledged = ok(client.post(f"/v1/sync/roots/{root['id']}/acknowledge", headers=headers("editor", revision=baseline["root_revision"]),
                                  json={"snapshot_id": baseline["snapshot_id"], "baseline_token": baseline["baseline_token"]}))
    assert acknowledged["baseline_ready"] is True
    with SessionLocal.begin() as db:
        change = db.scalar(select(Change))
        change.created_at = utcnow() - timedelta(days=91)
        db.flush()
        prune_changes(db, project["id"])
    expired = client.get(f"/v1/projects/{project['id']}/sync/changes", params={"cursor": 0}, headers=headers("editor"))
    assert expired.status_code == 410
    assert expired.json()["code"] == "sync_cursor_expired"
    assert client.post(f"/v1/sync/roots/{root['id']}/operations", headers=headers("viewer"),
                       json={"operation_key": "wrong-writer", "kind": "upload", "cursor": 1,
                             "baseline_token": baseline["baseline_token"]}).status_code == 403


def test_capture_tracks_hash_confirmation_and_private_access(client, headers, actors):
    session = ok(client.post("/v1/capture/sessions", headers=headers("editor"), json={
        "label": "Independent sources", "utc_origin": "2026-11-28T12:00:00Z", "monotonic_origin_ns": 123456789}))
    tracks = []
    for source in ("screen", "system_audio", "microphone", "camera"):
        tracks.append(ok(client.post(f"/v1/capture/sessions/{session['id']}/tracks", headers=headers("editor"),
                                     json={"source_kind": source, "source_reference": source + "-device",
                                           "encoding": {"codec": "fixture"}, "timescale": 1000000000})))
    content = b"sealed recording fixture"
    seal = {"sequence": 0, "start_ns": 0, "end_ns": 1000000000, "sha256": hashlib.sha256(content).hexdigest(),
            "size": len(content), "encoding": {"codec": "fixture"}, "local_durable": True}
    segment = ok(client.post(f"/v1/capture/sessions/{session['id']}/tracks/{tracks[0]['id']}/segments", headers=headers("editor"), json=seal))
    assert segment["local_cleanup_allowed"] is False
    assert client.get(f"/v1/capture/sessions/{session['id']}", headers=headers("admin")).status_code == 403
    with SessionLocal.begin() as db:
        asset = Asset(scope_key=f"private:{actors['editor'].id}", owner_id=actors["editor"].id,
                      audience="private", filename="recording.bin", path="recording.bin", path_key="recording.bin")
        db.add(asset)
        db.flush()
        wrong = AssetVersion(asset_id=asset.id, sha256="0" * 64, size=len(content), storage_key="test-only-not-downloaded",
                             filename="recording.bin", media_type="application/octet-stream")
        right = AssetVersion(asset_id=asset.id, sha256=seal["sha256"], size=len(content), storage_key="test-only-not-downloaded",
                             filename="recording.bin", media_type="application/octet-stream")
        db.add_all([wrong, right])
        db.flush()
        asset.current_version_id = right.id
        wrong_id, right_id = wrong.id, right.id
    endpoint = f"/v1/capture/segments/{segment['id']}/cloud-confirm"
    assert client.post(endpoint, headers=headers("editor", revision=segment["revision"]), json={"version_id": wrong_id}).status_code == 409
    confirmed = ok(client.post(endpoint, headers=headers("editor", revision=segment["revision"]), json={"version_id": right_id}))
    assert confirmed["local_cleanup_allowed"] is True
    gap = ok(client.post(f"/v1/capture/sessions/{session['id']}/gaps", headers=headers("editor"),
                          json={"track_id": tracks[1]["id"], "start_ns": 1000000000, "end_ns": 2000000000, "reason": "permission_revoked"}))
    assert gap["reason"] == "permission_revoked"
    # Distinct source tracks may have concurrent media times; one track may not overlap itself.
    assert client.post(f"/v1/capture/sessions/{session['id']}/tracks/{tracks[0]['id']}/segments", headers=headers("editor"), json={**seal, "sequence": 1}).status_code == 409
    assert client.post(f"/v1/capture/sessions/{session['id']}/tracks/{tracks[2]['id']}/segments", headers=headers("editor"), json=seal).status_code == 200

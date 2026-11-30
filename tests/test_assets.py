import hashlib

import httpx
import pytest
from fde.assets.models import AssetVersion
from fde.assets.service import clean_path, verify_upload
from fde.core.db import SessionLocal
from fde.core.errors import Problem
from fde.ingestion.service import handle_job
from fde.processing.models import Job
from fde.processing.service import job_dict
from sqlalchemy import select


def ok(response):
    assert response.status_code == 200, response.text
    return response.json()


def verified_upload(client, headers, project_id, content, *, name="editor", filename="证据.txt",
                    asset_id=None, base_version_id=None, audience="internal", claimed_hash=None,
                    media_type="text/plain"):
    prefix = "/v1/portal/uploads" if name == "customer" else "/v1/uploads"
    upload = ok(client.post(prefix, headers=headers(name), json={
        "project_id": project_id, "asset_id": asset_id, "filename": filename, "size": len(content),
        "media_type": media_type, "audience": audience, "base_version_id": base_version_id,
    }))
    part = ok(client.post(f"{prefix}/{upload['id']}/parts/1", headers=headers(name)))
    put = httpx.put(part["url"], content=content, timeout=15)
    assert put.status_code == 200, put.text
    completed = ok(client.post(f"{prefix}/{upload['id']}/complete", headers=headers(name, revision=upload["revision"]),
                               json={"sha256": claimed_hash or hashlib.sha256(content).hexdigest(),
                                     "parts": [{"number": 1, "etag": put.headers["etag"]}]}))
    with SessionLocal.begin() as db:
        verify_upload(db, {"payload": {"upload_id": upload["id"]}})
    return {**completed, "prefix": prefix}


def commit(client, headers, upload, *, name="editor", base=None, revision=None):
    return client.post(f"{upload['prefix']}/{upload['id']}/commit", headers=headers(name, revision=revision),
                       json={"base_version_id": base, "manifest": {"source": "test"}})


def test_multipart_hash_quarantine_and_controlled_download(client, headers, project, db):
    bad = verified_upload(client, headers, project["id"], b"bad payload", claimed_hash="0" * 64)
    quarantined = ok(client.get(f"/v1/uploads/{bad['id']}", headers=headers("editor")))
    assert quarantined["status"] == "quarantined"
    assert commit(client, headers, bad).status_code == 409
    assert db.scalar(select(AssetVersion.id)) is None

    good = verified_upload(client, headers, project["id"], "项目部署失败原因".encode(), filename="诊断.txt")
    version = ok(commit(client, headers, good))
    downloaded = client.get(f"/v1/assets/versions/{version['id']}/download", headers=headers("viewer"))
    assert downloaded.status_code == 200
    assert downloaded.content == "项目部署失败原因".encode()
    assert downloaded.headers["content-type"] == "application/octet-stream"
    assert client.get(f"/v1/portal/assets/versions/{version['id']}/download", headers=headers("customer")).status_code == 404
    assert client.get(f"/v1/assets/versions/{version['id']}/download", headers=headers("customer")).status_code == 401


def test_conditional_versions_revoke_and_restore(client, headers, actors, project):
    first = ok(commit(client, headers, verified_upload(client, headers, project["id"], b"first")))
    changes = [verified_upload(client, headers, project["id"], payload, asset_id=first["asset_id"],
                               base_version_id=first["id"]) for payload in (b"second", b"concurrent")]
    second = ok(commit(client, headers, changes[0], base=first["id"], revision=first["asset_revision"]))
    conflict = commit(client, headers, changes[1], base=first["id"], revision=first["asset_revision"])
    assert conflict.status_code == 409
    restored = ok(client.post(f"/v1/assets/{first['asset_id']}/restore", headers=headers("editor", revision=second["asset_revision"]),
                              json={"version_id": first["id"]}))
    assert restored["id"] not in {first["id"], second["id"]}
    assert restored["sha256"] == first["sha256"]
    assert restored["asset_revision"] > second["asset_revision"]
    pending = verified_upload(client, headers, project["id"], b"after revocation", filename="revoked.txt")
    current = ok(client.get(f"/v1/projects/{project['id']}", headers=headers()))
    ok(client.put(f"/v1/projects/{project['id']}/members/{actors['editor'].id}", headers=headers(revision=current["revision"]),
                  json={"role": "editor", "active": False}))
    assert commit(client, headers, pending).status_code == 403
    assert client.post(f"/v1/uploads/{pending['id']}/parts/2", headers=headers("editor")).status_code == 403


def test_deletion_invalidates_text_and_retains_tombstone(client, headers, project):
    uploaded = verified_upload(client, headers, project["id"], "罕见词汇量子棉花项目".encode())
    version = ok(commit(client, headers, uploaded))
    with SessionLocal.begin() as db:
        job = db.scalar(select(Job).where(Job.kind == "ingestion.parse"))
        assert handle_job(db, job_dict(job))["status"] == "succeeded"
    found = ok(client.get("/v1/search", params={"q": "量子棉花"}, headers=headers("viewer")))
    assert found["items"][0]["version_id"] == version["id"]
    ok(client.delete(f"/v1/assets/{version['asset_id']}", headers=headers("editor", revision=version["asset_revision"])))
    assert ok(client.get("/v1/search", params={"q": "量子棉花"}, headers=headers("viewer")))["items"] == []
    assert client.get(f"/v1/assets/versions/{version['id']}/download", headers=headers("viewer")).status_code == 410
    changes = ok(client.get(f"/v1/projects/{project['id']}/sync/changes", headers=headers("viewer")))
    assert changes["items"][-1]["payload"]["tombstone"] is True
    with SessionLocal.begin() as db:
        job = db.scalar(select(Job).where(Job.kind == "assets.cleanup"))
        assert handle_job(db, job_dict(job))["objects_deleted"] == 1
    stale_copy = verified_upload(client, headers, project["id"], b"offline old copy")
    assert commit(client, headers, stale_copy).status_code == 409


def test_portal_upload_is_private_and_owner_scoped(client, headers, project):
    uploaded = verified_upload(client, headers, project["id"], b"customer evidence", name="customer", audience="private")
    version = ok(commit(client, headers, uploaded, name="customer"))
    assert version["audience"] == "private"
    assert client.get(f"/v1/portal/uploads/{uploaded['id']}", headers=headers("other_customer")).status_code == 403
    # Upload permission does not grant access to the project's unreleased files, even this payload.
    assert client.get(f"/v1/portal/assets/versions/{version['id']}/download", headers=headers("customer")).status_code == 404


def test_private_inbox_attribution_keeps_audience_restricted(client, headers, project):
    uploaded = verified_upload(client, headers, None, b"private source", filename="独有私有文件.txt", audience="private")
    version = ok(commit(client, headers, uploaded))
    item = ok(client.post("/v1/inbox", headers=headers("editor"), json={"title": "Private imported source",
                        "source_kind": "manual_upload", "asset_version_id": version["id"], "completeness": "partial"}))
    assert item["continuous_capture"] is False
    candidate = ok(client.post(f"/v1/inbox/{item['id']}/candidates", headers=headers("editor", revision=item["revision"]),
                               json={"project_id": project["id"], "classification": "relevant"}))
    confirmed = ok(client.post(f"/v1/inbox/{item['id']}/candidates/{candidate['id']}/confirm",
                               headers=headers("editor", revision=candidate["item_revision"])))
    assert confirmed["audience"] == "private"
    for actor in ("viewer", "admin"):
        assert client.get(f"/v1/assets/{version['asset_id']}", headers=headers(actor)).status_code == 403
        assert ok(client.get("/v1/search", params={"q": "独有私有文件"}, headers=headers(actor)))["items"] == []


def test_paths_reject_escape_and_normalize_unicode():
    for path in ("../private", "/etc/passwd", "a\\b", "a/.git/config", "a//b", "a/./b", "a\x00b"):
        with pytest.raises(Problem):
            clean_path(path)
    assert clean_path("cafe\u0301.txt") == "café.txt"

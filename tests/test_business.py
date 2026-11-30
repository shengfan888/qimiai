"""Critical business integration scenarios; require the real PostgreSQL fixture."""

import hashlib
from uuid import uuid4

from fde.assets.models import Asset, AssetVersion
from fde.core.db import SessionLocal


def _headers(headers, name="admin", revision=None):
    result = headers(name)
    if revision is not None:
        result["If-Match"] = str(revision)
    return result


def _ok(response):
    assert response.status_code == 200, response.text
    return response.json()


def _project(client, headers, name="Customer project"):
    org = _ok(client.post("/v1/customer-orgs", json={"name": name}, headers=headers("admin", admin_session=True)))
    return _ok(
        client.post(
            "/v1/projects",
            json={
                "customer_org_id": org["id"],
                "name": name,
                "description": "internal commercial notes",
            },
            headers=headers("admin"),
        )
    )


def _member(client, headers, actors, project, name, role, active=True):
    current = _ok(client.get(f"/v1/projects/{project['id']}", headers=headers("admin")))
    return _ok(
        client.put(
            f"/v1/projects/{project['id']}/members/{actors[name].id}",
            json={"role": role, "active": active},
            headers=_headers(headers, revision=current["revision"]),
        )
    )


def _publish_project(client, headers, project, milestone_ids=None):
    current = _ok(client.get(f"/v1/projects/{project['id']}", headers=headers("admin")))
    return _ok(
        client.post(
            f"/v1/projects/{project['id']}/publish-progress",
            json={"summary": "Customer-visible progress", "milestone_ids": milestone_ids or []},
            headers=_headers(headers, revision=current["revision"]),
        )
    )


def _file_version(project_id, owner_id, content, asset_id=None):
    """Seed an already verified file; upload verification has separate resource tests."""
    with SessionLocal() as db:
        if asset_id:
            asset = db.get(Asset, asset_id)
        else:
            filename = f"delivery-{uuid4()}.txt"
            asset = Asset(
                project_id=project_id,
                scope_key=f"project:{project_id}",
                filename=filename,
                path=filename,
                path_key=filename,
                audience="internal",
                owner_id=owner_id,
            )
            db.add(asset)
            db.flush()
        version = AssetVersion(
            asset_id=asset.id,
            project_id=project_id,
            sha256=hashlib.sha256(content).hexdigest(),
            size=len(content),
            storage_key=f"fixture/{uuid4()}",
            filename=asset.filename,
            media_type="text/plain",
        )
        db.add(version)
        db.flush()
        asset.current_version_id = version.id
        db.commit()
        return {"id": version.id, "asset_id": asset.id, "sha256": version.sha256}


def test_customer_requirement_to_fixed_delivery_and_acceptance(client, actors, headers):
    project = _project(client, headers)
    project_id = project["id"]
    _member(client, headers, actors, project, "editor", "editor")
    _member(client, headers, actors, project, "customer", "customer_confirmer")
    _publish_project(client, headers, project)

    submission_body = {"title": "Export report", "body": "Export the approved monthly report"}
    original = _ok(
        client.post(
            f"/v1/portal/projects/{project_id}/submissions",
            json=submission_body,
            headers=headers("customer"),
        )
    )
    duplicate = _ok(
        client.post(
            f"/v1/portal/projects/{project_id}/submissions",
            json=submission_body,
            headers=headers("customer"),
        )
    )
    assert duplicate["id"] != original["id"]
    assert duplicate["duplicate_of"] == original["id"]
    assert duplicate["body"] == submission_body["body"]

    _ok(
        client.post(
            f"/v1/submissions/{original['id']}/clarifications",
            json={"body": "Internal estimate is confidential"},
            headers=_headers(headers, revision=1),
        )
    )
    portal_original = _ok(
        client.get(f"/v1/portal/submissions/{original['id']}", headers=headers("customer"))
    )
    assert portal_original["clarifications"] == []
    # An internal-only clarification must not make the customer's visible revision unusable.
    _ok(
        client.post(
            f"/v1/portal/submissions/{original['id']}/clarifications",
            json={"body": "Use CSV"},
            headers=_headers(headers, "customer", portal_original["revision"]),
        )
    )

    requirement = _ok(
        client.post(
            f"/v1/projects/{project_id}/requirements",
            json={
                "title": "Monthly CSV",
                "description": "Export approved rows to CSV",
                "submission_id": original["id"],
            },
            headers=headers("editor"),
        )
    )
    assert requirement["state"] == "draft"
    assert (
        client.get(
            f"/v1/portal/requirements/{requirement['id']}", headers=headers("customer")
        ).status_code
        == 404
    )
    requirement = _ok(
        client.post(
            f"/v1/requirements/{requirement['id']}/state",
            json={"state": "pending_confirmation"},
            headers=_headers(headers, "editor", requirement["revision"]),
        )
    )
    assert (
        client.post(
            f"/v1/requirements/{requirement['id']}/team-confirm",
            headers=_headers(headers, "editor", requirement["revision"]),
        ).status_code
        == 403
    )
    requirement = _ok(
        client.post(
            f"/v1/requirements/{requirement['id']}/team-confirm",
            headers=_headers(headers, revision=requirement["revision"]),
        )
    )
    assert [item["kind"] for item in requirement["confirmations"]] == ["team"]
    assert requirement["published_at"] is None
    published_requirement = _ok(
        client.post(
            f"/v1/requirements/{requirement['id']}/publish",
            headers=_headers(headers, revision=requirement["revision"]),
        )
    )
    requirement_detail = _ok(client.get(f"/v1/requirements/{requirement['id']}", headers=headers("admin")))
    assert requirement_detail["published_at"] == published_requirement["published_at"]
    assert (
        client.post(
            f"/v1/portal/requirements/{requirement['id']}/confirm",
            headers=_headers(headers, revision=published_requirement["revision"]),
        ).status_code
        == 403
    )
    _ok(
        client.post(
            f"/v1/portal/requirements/{requirement['id']}/confirm",
            headers=_headers(headers, "customer", published_requirement["revision"]),
        )
    )
    confirmed = _ok(client.get(f"/v1/requirements/{requirement['id']}", headers=headers("admin")))
    assert confirmed["state"] == "confirmed"
    assert {item["kind"] for item in confirmed["confirmations"]} == {"team", "customer"}

    task = _ok(
        client.post(
            f"/v1/projects/{project_id}/tasks",
            json={"title": "Build CSV export", "requirement_version_id": requirement["id"]},
            headers=headers("editor"),
        )
    )
    task = _ok(
        client.patch(
            f"/v1/tasks/{task['id']}",
            json={"state": "in_progress"},
            headers=_headers(headers, "editor", task["revision"]),
        )
    )
    assert (
        client.patch(
            f"/v1/tasks/{task['id']}",
            json={"state": "completed"},
            headers=_headers(headers, "editor", task["revision"]),
        ).status_code
        == 409
    )
    assert (
        client.patch(
            f"/v1/tasks/{task['id']}",
            json={"state": "blocked"},
            headers=_headers(headers, "editor", task["revision"]),
        ).status_code
        == 422
    )
    commit = {
        "repo_id": "report",
        "remote": "https://example.test/repo.git",
        "commit_sha": "a" * 40,
    }
    _ok(
        client.post(
            f"/v1/tasks/{task['id']}/commits",
            json=commit,
            headers=_headers(headers, "editor", task["revision"]),
        )
    )

    version = _file_version(project_id, actors["admin"].id, b"delivered version")
    release_body = {
        "title": "CSV delivery",
        "notes": "Review fixed report",
        "asset_version_ids": [version["id"]],
        "commits": [commit],
        "requirement_version_ids": [requirement["id"]],
    }
    release = _ok(
        client.post(
            f"/v1/projects/{project_id}/releases", json=release_body, headers=headers("editor")
        )
    )
    assert (
        client.post(
            f"/v1/releases/{release['id']}/freeze",
            headers=_headers(headers, "editor", release["revision"]),
        ).status_code
        == 403
    )
    release = _ok(
        client.post(
            f"/v1/releases/{release['id']}/freeze",
            headers=_headers(headers, revision=release["revision"]),
        )
    )
    frozen = release["manifest"]
    assert (
        client.put(
            f"/v1/releases/{release['id']}",
            json={**release_body, "title": "Changed"},
            headers=_headers(headers, revision=release["revision"]),
        ).status_code
        == 409
    )
    release = _ok(
        client.post(
            f"/v1/releases/{release['id']}/publish",
            headers=_headers(headers, revision=release["revision"]),
        )
    )

    _file_version(project_id, actors["admin"].id, b"newer work in progress", version["asset_id"])
    new_requirement = _ok(
        client.post(
            f"/v1/requirements/{requirement['id']}/versions",
            json={"title": "CSV v2", "description": "Add another column"},
            headers=_headers(headers, revision=confirmed["revision"]),
        )
    )
    assert new_requirement["state"] == "draft"
    assert _ok(client.get(f"/v1/requirements/{new_requirement['id']}", headers=headers("admin")))["published_at"] is None
    public_release = _ok(
        client.get(f"/v1/portal/releases/{release['id']}", headers=headers("customer"))
    )
    assert public_release["manifest"] == frozen
    assert public_release["acceptance"] is None
    assert public_release["manifest"]["files"][0]["id"] == version["id"]
    assert public_release["manifest"]["files"][0]["sha256"] == version["sha256"]
    assert public_release["manifest"]["commits"][0]["commit_sha"] == "a" * 40
    assert (
        client.post(
            f"/v1/portal/releases/{release['id']}/acceptance",
            json={"decision": "accept", "manifest_sha256": "0" * 64},
            headers=_headers(headers, "customer", public_release["revision"]),
        ).status_code
        == 409
    )
    acceptance = _ok(
        client.post(
            f"/v1/portal/releases/{release['id']}/acceptance",
            json={"decision": "accept", "comment": "Approved the exact delivered report",
                  "manifest_sha256": public_release["manifest_sha256"]},
            headers=_headers(headers, "customer", public_release["revision"]),
        )
    )
    assert acceptance["release"]["state"] == "accepted"
    assert acceptance["acceptance"]["principal_id"] == actors["customer"].id
    assert acceptance["acceptance"]["manifest_sha256"] == public_release["manifest_sha256"]
    for path, user in [(f"/v1/releases/{release['id']}", "admin"),
                       (f"/v1/portal/releases/{release['id']}", "customer")]:
        detail = _ok(client.get(path, headers=headers(user)))
        assert detail["acceptance"] == acceptance["acceptance"]
        assert detail["acceptance"]["created_at"]
        assert detail["acceptance"]["comment"] == "Approved the exact delivered report"
        assert detail["manifest"] == frozen


def test_portal_projection_cross_customer_and_project_revocation(client, actors, headers):
    first, second = _project(client, headers, "First"), _project(client, headers, "Second")
    _member(client, headers, actors, first, "customer", "customer_confirmer")
    _member(client, headers, actors, second, "customer", "customer_submitter")
    _member(client, headers, actors, second, "other_customer", "customer_submitter")
    visible = _ok(
        client.post(
            f"/v1/projects/{first['id']}/milestones",
            json={"title": "Published milestone"},
            headers=headers("admin"),
        )
    )
    _ok(
        client.post(
            f"/v1/projects/{first['id']}/milestones",
            json={"title": "Secret internal milestone"},
            headers=headers("admin"),
        )
    )
    _publish_project(client, headers, first, [visible["id"]])
    _publish_project(client, headers, second)
    portal = _ok(client.get(f"/v1/portal/projects/{first['id']}", headers=headers("customer")))
    assert "description" not in portal and "owner_id" not in portal
    assert [item["title"] for item in portal["milestones"]] == ["Published milestone"]
    assert (
        client.get(
            f"/v1/portal/projects/{first['id']}", headers=headers("other_customer")
        ).status_code
        == 403
    )
    # Internal routes do not consume the portal cookie at all.
    assert client.get(f"/v1/projects/{first['id']}", headers=headers("customer")).status_code == 401
    assert (
        client.get(f"/v1/projects/{first['id']}/members", headers=headers("customer")).status_code
        == 401
    )
    _member(client, headers, actors, first, "customer", "customer_confirmer", active=False)
    assert (
        client.get(f"/v1/portal/projects/{first['id']}", headers=headers("customer")).status_code
        == 403
    )
    assert (
        client.get(f"/v1/portal/projects/{second['id']}", headers=headers("customer")).status_code
        == 200
    )


def test_requirement_supersession_and_targeted_release_permissions(client, actors, headers):
    project = _project(client, headers)
    _member(client, headers, actors, project, "customer", "customer_confirmer")
    _member(client, headers, actors, project, "other_customer", "customer_submitter")
    _publish_project(client, headers, project)
    requirement = _ok(
        client.post(
            f"/v1/projects/{project['id']}/requirements",
            json={"title": "Version one", "description": "Original scope"},
            headers=headers("admin"),
        )
    )
    requirement = _ok(
        client.post(
            f"/v1/requirements/{requirement['id']}/state",
            json={"state": "pending_confirmation"},
            headers=_headers(headers, revision=requirement["revision"]),
        )
    )
    requirement = _ok(
        client.post(
            f"/v1/requirements/{requirement['id']}/team-confirm",
            headers=_headers(headers, revision=requirement["revision"]),
        )
    )
    public = _ok(
        client.post(
            f"/v1/requirements/{requirement['id']}/publish",
            headers=_headers(headers, revision=requirement["revision"]),
        )
    )
    current = _ok(client.get(f"/v1/requirements/{requirement['id']}", headers=headers("admin")))
    new_version = _ok(
        client.post(
            f"/v1/requirements/{requirement['id']}/versions",
            json={"title": "Version two", "description": "Changed scope"},
            headers=_headers(headers, revision=current["revision"]),
        )
    )
    old_public = _ok(
        client.get(f"/v1/portal/requirements/{requirement['id']}", headers=headers("customer"))
    )
    assert old_public["state"] == "superseded"
    assert (
        client.post(
            f"/v1/portal/requirements/{requirement['id']}/confirm",
            headers=_headers(headers, "customer", old_public["revision"]),
        ).status_code
        == 409
    )
    assert (
        client.get(
            f"/v1/portal/requirements/{new_version['id']}", headers=headers("customer")
        ).status_code
        == 404
    )
    assert public["id"] == requirement["id"]

    release = _ok(
        client.post(
            f"/v1/projects/{project['id']}/releases",
            json={
                "title": "Targeted delivery",
                "audience_principal_ids": [actors["customer"].id],
                "commits": [
                    {
                        "repo_id": "repo",
                        "remote": "https://example.test/repo.git",
                        "commit_sha": "b" * 40,
                    }
                ],
            },
            headers=headers("admin"),
        )
    )
    release = _ok(
        client.post(
            f"/v1/releases/{release['id']}/freeze",
            headers=_headers(headers, revision=release["revision"]),
        )
    )
    assert (
        client.get(f"/v1/portal/releases/{release['id']}", headers=headers("customer")).status_code
        == 404
    )
    release = _ok(
        client.post(
            f"/v1/releases/{release['id']}/publish",
            headers=_headers(headers, revision=release["revision"]),
        )
    )
    assert (
        client.get(
            f"/v1/portal/releases/{release['id']}", headers=headers("other_customer")
        ).status_code
        == 404
    )
    listed = _ok(
        client.get(
            f"/v1/portal/projects/{project['id']}/releases", headers=headers("other_customer")
        )
    )
    assert listed["items"] == []
    assert client.post(
        f"/v1/portal/releases/{release['id']}/acceptance",
        json={"decision": "accept", "manifest_sha256": release["manifest_sha256"]},
        headers=_headers(headers, "other_customer", release["revision"]),
    ).status_code in {403, 404}
    public = _ok(client.get(f"/v1/portal/releases/{release['id']}", headers=headers("customer")))
    rejected = _ok(client.post(f"/v1/portal/releases/{release['id']}/acceptance",
        json={"decision": "reject", "comment": "Restore the agreed column order",
              "manifest_sha256": public["manifest_sha256"]},
        headers=_headers(headers, "customer", public["revision"])))
    for path, user in [(f"/v1/releases/{release['id']}", "admin"),
                       (f"/v1/portal/releases/{release['id']}", "customer")]:
        detail = _ok(client.get(path, headers=headers(user)))
        assert detail["state"] == "rejected"
        assert detail["acceptance"] == rejected["acceptance"]
        assert detail["acceptance"]["comment"] == "Restore the agreed column order"
        assert detail["acceptance"]["principal_id"] == actors["customer"].id
    assert client.get(f"/v1/portal/releases/{release['id']}", headers=headers("other_customer")).status_code == 404
    _member(client, headers, actors, project, "customer", "customer_confirmer", active=False)
    assert client.get(f"/v1/portal/releases/{release['id']}", headers=headers("customer")).status_code == 403


def test_explicit_customer_material_submission_shares_fixed_copy_only(client, actors, headers):
    from test_assets import commit, verified_upload

    project = _project(client, headers)
    _member(client, headers, actors, project, "editor", "editor")
    _member(client, headers, actors, project, "customer", "customer_submitter")
    _member(client, headers, actors, project, "other_customer", "customer_submitter")
    _publish_project(client, headers, project)
    upload = verified_upload(
        client,
        headers,
        project["id"],
        b"customer supplied evidence",
        name="customer",
        audience="private",
    )
    source = _ok(commit(client, headers, upload, name="customer"))
    assert (
        client.get(f"/v1/assets/{source['asset_id']}", headers=headers("admin")).status_code == 403
    )
    submission = _ok(
        client.post(
            f"/v1/portal/projects/{project['id']}/submissions",
            json={
                "title": "Material response",
                "body": "Please use this exact uploaded version",
                "asset_version_ids": [source["id"]],
            },
            headers=headers("customer"),
        )
    )
    shared_id = submission["asset_version_ids"][0]
    assert shared_id != source["id"]
    download = client.get(f"/v1/assets/versions/{shared_id}/download", headers=headers("editor"))
    assert download.status_code == 200
    assert download.content == b"customer supplied evidence"
    assert (
        client.get(f"/v1/assets/{source['asset_id']}", headers=headers("admin")).status_code == 403
    )
    assert (
        client.get(
            f"/v1/portal/submissions/{submission['id']}", headers=headers("other_customer")
        ).status_code
        == 404
    )


def test_device_telemetry_isolation_and_truthful_operations_status(client, actors, headers, project):
    from datetime import timedelta

    from fde.capture.models import CaptureSession, Gap, Segment, Track
    from fde.core.db import new_id, utcnow
    from fde.execution.models import ProviderIdentityLink
    from fde.identity.models import Device, DeviceTelemetry
    from fde.identity.service import create_session, digest
    from fde.model_gateway.models import ModelInvocation
    from fde.notifications.models import Outbox
    from fde.processing.models import Job
    from fde.sync.models import ProjectCursor, SyncOperation, SyncRoot

    device_id = actors["editor"].device_id
    path = f"/v1/devices/{device_id}/telemetry"
    other_token = f"same-owner-device-{uuid4()}"
    now = utcnow()
    payload = {"agent_running": True, "pending_operations": 2,
        "oldest_pending_at": (now - timedelta(seconds=90)).isoformat(), "disk_available_bytes": 123456,
        "recording_state": "recording", "recording_tracks": [{"kind": "microphone", "rms": 0.25,
            "seconds_since_sample": 0.2, "seconds_since_write": None, "stalled": False}],
        "pending_recording_duration_ms": 2000}
    stale_identity = {**headers("editor", revision=0), "X-FDE-Principal": actors["viewer"].id}
    denied_read = client.get(path, headers=stale_identity)
    assert denied_read.status_code == 409 and denied_read.json()["code"] == "identity_changed"
    denied_write = client.post(path, json=payload, headers=stale_identity)
    assert denied_write.status_code == 409 and denied_write.json()["code"] == "identity_changed"
    assert _ok(client.get(path, headers=headers("editor")))["revision"] == 0
    assert client.post(path, json=payload, headers=headers("editor")).status_code == 428
    same_key = headers("editor", revision=0)
    receipt = _ok(client.post(path, json=payload, headers=same_key))
    assert receipt["revision"] == 1 and receipt["device_id"] == device_id
    assert _ok(client.post(path, json=payload, headers=same_key)) == receipt
    denied_replay = client.post(path, json=payload,
        headers={**same_key, "X-FDE-Principal": actors["viewer"].id})
    assert denied_replay.status_code == 409 and denied_replay.json()["code"] == "identity_changed"
    assert _ok(client.get(path, headers={**headers("editor"),
        "X-FDE-Principal": actors["editor"].id}))["revision"] == 1
    assert client.post(path, json=payload, headers=headers("editor", revision=0)).json()["current_revision"] == 1
    assert client.post(path, json={**payload, "path": "/private/not-telemetry"},
        headers=headers("editor", revision=1)).status_code == 422
    assert client.get(path, headers=headers("viewer")).status_code == 403
    assert client.get("/v1/admin/status", headers=headers("editor")).status_code == 403
    with SessionLocal.begin() as db:
        db.add(Device(principal_id=actors["editor"].id, name="other same-owner device",
            token_hash=digest(other_token), expires_at=now + timedelta(days=1)))
        _, browser_token, csrf = create_session(db, actors["editor"].id, "internal")
    # The same principal is insufficient: replay must still require this exact device.
    assert client.post(path, json=payload, headers={**same_key,
        "Authorization": f"Bearer {other_token}"}).status_code == 403
    browser_headers = {"Cookie": f"fde_internal={browser_token}", "X-CSRF-Token": csrf,
        "Origin": "http://localhost:5173", "Idempotency-Key": same_key["Idempotency-Key"], "If-Match": "0"}
    assert client.get(path, headers=browser_headers).status_code == 403
    assert client.post(path, json=payload, headers=browser_headers).status_code == 403

    version = _file_version(project["id"], actors["editor"].id, b"bytes")
    with SessionLocal.begin() as db:
        original = db.get(AssetVersion, version["id"])
        db.add(AssetVersion(asset_id=original.asset_id, project_id=original.project_id,
            sha256=original.sha256, size=original.size, storage_key=original.storage_key,
            filename=original.filename, media_type=original.media_type, restored_from_id=original.id))
        db.add(Job(kind="fixture.failure", actor_id=actors["admin"].id, project_id=project["id"],
            payload={"body": "private-job-body"}, idempotency_key=str(uuid4()), state="dead"))
        db.add(Outbox(envelope={}, created_at=now - timedelta(seconds=120)))
        db.add(ProviderIdentityLink(owner_id=actors["editor"].id, device_id=device_id,
            provider="vibe42", account="private-provider-account", team="private-team",
            profile="private-profile", cli_version="0.1.0", executable_sha256="0" * 64,
            capabilities=["agent.view.thread.v1"], verified_at=now))
        root = SyncRoot(id=new_id(), project_id=project["id"], owner_id=actors["editor"].id,
            device_id=device_id, root_fingerprint="private-root-fingerprint", writer_id="fixture",
            accepted_cursor=7, baseline_ready=True)
        db.add_all([root, ProjectCursor(project_id=project["id"], position=12, minimum_cursor=3)])
        db.add(SyncOperation(root_id=root.id, operation_key=str(uuid4()), kind="upload", state="discovered",
            detail={"path": "private-sync-path"}))
        capture = CaptureSession(id=new_id(), owner_id=actors["editor"].id, device_id=device_id,
            label="private-capture-title", utc_origin=now, monotonic_origin_ns=0)
        track = Track(id=new_id(), session_id=capture.id, source_kind="microphone",
            source_reference="private-window-reference", encoding={}, timescale=1_000_000_000)
        db.add_all([capture, track])
        db.add(Gap(session_id=capture.id, track_id=track.id, start_ns=0, end_ns=2_000_000_000,
            reason="fixture", detail="private-gap-detail"))
        db.add(Segment(session_id=capture.id, track_id=track.id, sequence=1, start_ns=0,
            end_ns=2_000_000_000, sha256="0" * 64, size=10, encoding={}))
        for state, usage in [("succeeded", {"prompt_tokens": 7, "completion_tokens": 9, "total_tokens": 16}), ("unknown", {})]:
            db.add(ModelInvocation(call_key=str(uuid4()), project_id=project["id"], actor_id=actors["editor"].id,
                provider="fixture", model="fixture", purpose="summary", prompt_version="1", state=state,
                policy_revision=1, request_hash="0" * 64, usage=usage))

    response = client.get("/v1/admin/status", headers=headers("admin", admin_session=True))
    status = _ok(response)
    assert status["job_queue"]["dead_count"] == 1
    assert status["events"]["oldest_pending_age_seconds"] >= 120
    assert status["devices"]["online_count"] == 1
    device = next(item for item in status["devices"]["items"] if item["id"] == device_id)
    assert device["report_status"] == "current" and device["online_status"] == "online"
    assert device["observation"]["pending_recording_duration_ms"] == 2000
    assert device["observation"]["sync_conflict_count"] is None  # Older agents may omit the new field.
    assert device["observation"]["recording_tracks"][0]["seconds_since_write"] is None
    assert status["devices"]["unreported_count"] >= 1
    assert status["provider_reports"]["fresh_count"] == 1
    assert status["provider_reports"]["items"][0]["version_matrix_status"] == "unreported"
    assert status["sync"]["lagging_roots_count"] == 1
    assert status["sync"]["items"][0]["behind_by"] == 5
    assert status["sync"]["conflict_count"] is None
    assert status["sync"]["conflict_status"] == "unreported"
    assert status["sync"]["conflict_reported_device_count"] == 0
    assert status["sync"]["conflict_oldest_report_at"] is None
    assert status["capture"]["reported_gap_track_milliseconds"] == 2000
    assert status["capture"]["unconfirmed_registered_segments_count"] == 1
    assert status["model_usage"]["total"] == {"tokens": 16, "reported_invocations": 1}
    assert status["model_usage"]["unknown_count"] == 1
    assert status["storage"]["registered_version_bytes"] == 10
    assert status["storage"]["retained_unique_blob_bytes"] == 5
    assert status["storage"]["physical_storage_bytes"] is None
    assert status["client_telemetry"]["source_delay_seconds"] is None
    assert "private-" not in response.text

    assert client.post(path, json={**payload, "sync_conflict_count": -1},
        headers=headers("editor", revision=1)).status_code == 422
    measured = _ok(client.post(path, json={**payload, "sync_conflict_count": 3},
        headers=headers("editor", revision=1)))
    reported = _ok(client.get("/v1/admin/status", headers=headers("admin", admin_session=True)))
    device = next(item for item in reported["devices"]["items"] if item["id"] == device_id)
    assert device["observation"]["sync_conflict_count"] == 3
    assert reported["sync"]["conflict_count"] == 3
    assert reported["sync"]["conflict_status"] == "current"
    assert reported["sync"]["conflict_reported_device_count"] == 1
    assert reported["sync"]["conflict_unreported_device_count"] >= 1
    assert reported["sync"]["conflict_oldest_report_at"] == measured["received_at"]

    with SessionLocal.begin() as db:
        telemetry = db.query(DeviceTelemetry).filter_by(device_id=device_id).one()
        telemetry.received_at = utcnow() - timedelta(seconds=121)
    stale = _ok(client.get("/v1/admin/status", headers=headers("admin", admin_session=True)))
    device = next(item for item in stale["devices"]["items"] if item["id"] == device_id)
    assert device["report_status"] == "stale" and device["online_status"] == "offline"
    assert device["observation"]["disk_available_bytes"] == 123456  # retained historical value
    assert device["observation"]["sync_conflict_count"] == 3
    assert stale["sync"]["conflict_count"] is None  # Stale is not a current zero.
    assert stale["sync"]["conflict_status"] == "stale"
    assert stale["sync"]["conflict_stale_device_count"] == 1
    assert stale["devices"]["online_count"] == 0
    latest = _ok(client.get(path, headers=headers("editor")))
    _ok(client.post(path, json={**payload, "sync_conflict_count": 0},
        headers=headers("editor", revision=latest["revision"])))
    empty = _ok(client.get("/v1/admin/status", headers=headers("admin", admin_session=True)))
    assert empty["sync"]["conflict_count"] == 0 and empty["sync"]["conflict_status"] == "current"
    _ok(client.delete(f"/v1/devices/{device_id}", headers=headers("editor", revision=1)))
    assert client.get(path, headers=headers("editor")).status_code == 401
    assert client.post(path, json=payload, headers=same_key).status_code == 401
    revoked = _ok(client.get("/v1/admin/status", headers=headers("admin", admin_session=True)))
    assert revoked["devices"]["online_count"] == 0
    assert revoked["sync"]["conflict_count"] is None
    assert revoked["sync"]["conflict_reported_device_count"] == 0

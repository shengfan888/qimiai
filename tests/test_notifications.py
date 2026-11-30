"""Durable recipient projections and current-audience authorization scenarios."""

from datetime import timedelta

from fde.core.config import settings
from fde.core.db import SessionLocal, utcnow
from fde.notifications.models import EventLog, Notification
from fde.notifications.service import dispatch_batch, prune_events
from sqlalchemy import func, select, update
from test_business import _member, _ok, _publish_project


def _dispatch():
    with SessionLocal.begin() as db:
        return dispatch_batch(db)


def _notices(client, headers, name, *, portal=False, **params):
    path = "/v1/portal/notifications" if portal else "/v1/notifications"
    return _ok(client.get(path, params=params, headers=headers(name)))


def test_owner_submission_todo_survives_event_cleanup_and_read_replay(client, headers, actors, project):
    _publish_project(client, headers, project)
    submission = _ok(client.post(
        f"/v1/portal/projects/{project['id']}/submissions",
        json={"title": "Sensitive customer title", "body": "Confidential customer evidence"},
        headers=headers("customer"),
    ))
    assert _dispatch() > 0
    assert _dispatch() == 0
    notifications = _notices(client, headers, "admin")["items"]
    assert len(notifications) == 1
    notice = notifications[0]
    assert notice["code"] == "submission_received"
    assert notice["target"] == {"type": "submission", "id": submission["id"]}
    assert notice["requires_action"] and notice["resolved_at"] is None
    assert "Sensitive customer title" not in str(notifications)
    assert "Confidential customer evidence" not in str(notifications)
    assert _notices(client, headers, "editor")["items"] == []
    assert all(row["code"] != "submission_received" for row in _notices(client, headers, "customer", portal=True)["items"])
    with SessionLocal.begin() as db:
        assert db.scalar(select(func.count()).select_from(Notification).where(
            Notification.recipient_id == actors["admin"].id,
            Notification.target_id == submission["id"],
        )) == 1
        db.execute(update(EventLog).values(
            created_at=utcnow() - timedelta(days=settings.event_retention_days + 1),
        ))
        prune_events(db)
        assert db.scalar(select(func.count()).select_from(EventLog)) == 0
    assert _notices(client, headers, "admin", unread_only=True)["items"][0]["id"] == notice["id"]

    original_headers = headers("admin", revision=notice["revision"])
    response = client.post(f"/v1/notifications/{notice['id']}/read", headers=original_headers)
    read = _ok(response)
    replay = client.post(f"/v1/notifications/{notice['id']}/read", headers=original_headers)
    assert _ok(replay) == read
    assert replay.headers["Idempotency-Replayed"] == "true"
    assert read["read_at"] is not None and read["resolved_at"] is None
    summary = _ok(client.get("/v1/notifications/summary", headers=headers("admin")))
    assert summary["unread_count"] == 0 and summary["open_todo_count"] == 1
    assert summary["email_delivery"] == "disabled"
    resolved = _ok(client.post(f"/v1/notifications/{notice['id']}/resolve",
                              headers=headers("admin", revision=read["revision"])))
    assert resolved["resolved_at"] is not None
    assert _ok(client.get("/v1/notifications/summary", headers=headers("admin")))["open_todo_count"] == 0


def test_private_notice_uses_current_membership_and_rejects_replay_after_leaving(client, headers, actors, project):
    conversation = _ok(client.post(
        f"/v1/projects/{project['id']}/conversations",
        json={"kind": "private", "title": "Secret private subject", "principal_ids": [actors["viewer"].id]},
        headers=headers("editor"),
    ))
    message = _ok(client.post(
        f"/v1/conversations/{conversation['id']}/messages",
        json={"client_message_id": "notification-private-one", "body": "Never put this private body in a notice"},
        headers=headers("editor"),
    ))
    _dispatch()
    notice = _notices(client, headers, "viewer")["items"][0]
    assert notice["target"] == {"type": "message", "id": message["id"]}
    assert notice["text"] == "你有一条新消息"
    assert "Secret private subject" not in str(notice)
    assert "Never put this private body" not in str(notice)
    assert _notices(client, headers, "editor")["items"] == []
    assert _notices(client, headers, "admin")["items"] == []
    assert client.get(f"/v1/notifications/{notice['id']}", headers=headers("admin")).status_code == 404

    # An unrelated project member change must not permanently hide still-visible messages.
    _member(client, headers, actors, project, "other_customer", "customer_submitter")
    assert _notices(client, headers, "viewer")["items"][0]["id"] == notice["id"]
    assert client.get(f"/v1/portal/notifications/{notice['id']}", headers=headers("other_customer")).status_code == 404
    original_headers = headers("viewer", revision=notice["revision"])
    _ok(client.post(f"/v1/notifications/{notice['id']}/read", headers=original_headers))
    _ok(client.put(
        f"/v1/conversations/{conversation['id']}/members/{actors['viewer'].id}",
        json={"active": False}, headers=headers("viewer", revision=conversation["revision"]),
    ))
    assert _notices(client, headers, "viewer")["items"] == []
    assert client.get(f"/v1/notifications/{notice['id']}", headers=headers("viewer")).status_code == 404
    assert client.post(f"/v1/notifications/{notice['id']}/read", headers=original_headers).status_code == 409
    summary = _ok(client.get("/v1/notifications/summary", headers=headers("viewer")))
    assert summary["unread_count"] == 0 and summary["groups"] == []


def test_portal_notices_target_release_audience_and_recheck_revocation(client, headers, actors, project):
    _member(client, headers, actors, project, "other_customer", "customer_confirmer")
    _publish_project(client, headers, project)
    requirement = _ok(client.post(
        f"/v1/projects/{project['id']}/requirements",
        json={"title": "Nonpublic requirement title", "description": "Requirement scope"},
        headers=headers("admin"),
    ))
    requirement = _ok(client.post(f"/v1/requirements/{requirement['id']}/state",
        json={"state": "pending_confirmation"}, headers=headers("admin", revision=requirement["revision"])))
    requirement = _ok(client.post(f"/v1/requirements/{requirement['id']}/team-confirm",
                                 headers=headers("admin", revision=requirement["revision"])))
    requirement = _ok(client.post(f"/v1/requirements/{requirement['id']}/publish",
                                 headers=headers("admin", revision=requirement["revision"])))
    release = _ok(client.post(f"/v1/projects/{project['id']}/releases",
        json={"title": "Targeted confidential release", "audience_principal_ids": [actors["customer"].id],
              "commits": [{"repo_id": "repo", "remote": "https://example.test/repo.git", "commit_sha": "c" * 40}]},
        headers=headers("admin")))
    release = _ok(client.post(f"/v1/releases/{release['id']}/freeze",
                             headers=headers("admin", revision=release["revision"])))
    _ok(client.post(f"/v1/releases/{release['id']}/publish", headers=headers("admin", revision=release["revision"])))
    _dispatch()

    first = _notices(client, headers, "customer", portal=True, limit=1)
    assert len(first["items"]) == 1 and first["next_cursor"] is not None
    following = _notices(client, headers, "customer", portal=True, after=first["next_cursor"])
    all_notices = first["items"] + following["items"]
    assert len({item["id"] for item in all_notices}) == 3
    assert {item["code"] for item in all_notices} == {"progress_published", "requirement_published", "release_published"}
    assert "Targeted confidential release" not in str(all_notices)
    assert "Nonpublic requirement title" not in str(all_notices)
    release_notice = next(item for item in all_notices if item["code"] == "release_published")
    other_notices = _notices(client, headers, "other_customer", portal=True)["items"]
    assert all(item["code"] != "release_published" for item in other_notices)
    assert client.get(f"/v1/portal/notifications/{release_notice['id']}", headers=headers("other_customer")).status_code == 404
    read_headers = headers("customer", revision=release_notice["revision"])
    read = _ok(client.post(f"/v1/portal/notifications/{release_notice['id']}/read", headers=read_headers))
    assert _ok(client.post(f"/v1/portal/notifications/{release_notice['id']}/read", headers=read_headers)) == read

    _ok(client.post(f"/v1/portal/requirements/{requirement['id']}/confirm",
                    headers=headers("customer", revision=requirement["revision"])))
    _dispatch()
    owner_notices = _notices(client, headers, "admin")["items"]
    assert any(item["code"] == "requirement_confirmed" and item["target"]["id"] == requirement["id"] for item in owner_notices)
    assert all(item["code"] != "requirement_published" for item in _notices(client, headers, "customer", portal=True)["items"])

    _member(client, headers, actors, project, "customer", "customer_confirmer", active=False)
    assert _notices(client, headers, "customer", portal=True)["items"] == []
    assert client.get(f"/v1/portal/notifications/{release_notice['id']}", headers=headers("customer")).status_code == 403
    assert client.post(f"/v1/portal/notifications/{release_notice['id']}/read", headers=read_headers).status_code in {403, 409}
    assert _ok(client.get("/v1/portal/notifications/summary", headers=headers("customer")))["unread_count"] == 0

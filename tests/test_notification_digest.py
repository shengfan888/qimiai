"""SMTP is fully mocked; PostgreSQL records prove per-day and unknown-send behavior."""

import smtplib
import ssl
from email import policy
from email.parser import BytesParser

from fde.core.config import settings
from fde.core.db import SessionLocal, utcnow
from fde.notifications.email import maintenance_email
from fde.notifications.email_models import EmailDelivery
from fde.notifications.service import dispatch_batch
from sqlalchemy import select
from test_business import _member, _ok, _publish_project


def _smtp(monkeypatch, *, unknown=False, security="ssl"):
    for key, value in {"email_digest_enabled": True, "smtp_host": "smtp.example.test",
                       "smtp_port": 465 if security == "ssl" else 587,
                       "smtp_security": security, "smtp_from_address": "workbench@example.test",
                       "smtp_username": "", "smtp_password": "", "smtp_timeout_seconds": 5}.items():
        monkeypatch.setattr(settings, key, value)
    attempts = []

    class FakeSMTP:
        def __init__(self, host, port, *, timeout, context=None):
            self.secure = context is not None
            self.recipient = None
            if context is not None:
                assert context.verify_mode == ssl.CERT_REQUIRED and context.check_hostname

        def ehlo(self):
            return 250, b"ok"

        def starttls(self, *, context):
            assert context.verify_mode == ssl.CERT_REQUIRED and context.check_hostname
            self.secure = True
            return 220, b"ready"

        def mail(self, sender):
            assert self.secure
            return 250, b"ok"

        def rcpt(self, recipient):
            self.recipient = recipient
            return 250, b"ok"

        def data(self, content):
            attempts.append({"recipient": self.recipient, "content": content})
            if unknown:
                raise smtplib.SMTPServerDisconnected("Simulated lost DATA reply")
            return 250, b"accepted"

        def close(self):
            pass

    monkeypatch.setattr("fde.notifications.smtp.smtplib.SMTP_SSL", FakeSMTP)
    monkeypatch.setattr("fde.notifications.smtp.smtplib.SMTP", FakeSMTP)
    return attempts


def _dispatch():
    with SessionLocal.begin() as db:
        dispatch_batch(db)


def _deliver(principal_id):
    with SessionLocal.begin() as db:
        return maintenance_email(db, {"recipient_id": principal_id,
            "window_date": utcnow().date().isoformat()})


def test_digest_opt_in_and_independent_once_per_day_receipt(client, headers, actors, project, monkeypatch):
    attempts = _smtp(monkeypatch)
    _publish_project(client, headers, project)
    _ok(client.post(f"/v1/portal/projects/{project['id']}/submissions",
        json={"title": "Confidential customer title", "body": "Never email this original body"},
        headers=headers("customer")))
    _dispatch()
    initial = _ok(client.get("/v1/notifications/email-preference", headers=headers("admin")))
    assert initial["enabled"] is False and initial["revision"] == 0
    assert client.put("/v1/notifications/email-preference",
        json={"enabled": True, "email": "attacker@example.test"},
        headers=headers("admin", revision=0)).status_code == 422
    opted_in = _ok(client.put("/v1/notifications/email-preference", json={"enabled": True},
                             headers=headers("admin", revision=0)))
    opted_out = _ok(client.put("/v1/notifications/email-preference", json={"enabled": False},
                              headers=headers("admin", revision=opted_in["revision"])))
    assert _deliver(actors["admin"].id)["status"] == "opted_out"
    assert attempts == []
    _ok(client.put("/v1/notifications/email-preference", json={"enabled": True},
                   headers=headers("admin", revision=opted_out["revision"])))
    # Even if the workflow transaction is lost, SMTP acceptance stays committed independently.
    with SessionLocal() as db:
        sent = maintenance_email(db, {"recipient_id": actors["admin"].id,
            "window_date": utcnow().date().isoformat()})
        assert sent["status"] == "sent"
        db.rollback()
    repeated = _deliver(actors["admin"].id)
    assert repeated["status"] == "sent" and repeated["replayed"] is True
    assert len(attempts) == 1 and attempts[0]["recipient"] == "admin@test.invalid"
    message = BytesParser(policy=policy.default).parsebytes(attempts[0]["content"])
    body = message.get_content()
    assert "1 条未读通知" in body and "1 项未处理待办" in body
    assert "Confidential customer title" not in body and "Never email this original body" not in body
    assert project["id"] not in body and project["name"] not in body
    with SessionLocal() as db:
        rows = db.scalars(select(EmailDelivery).where(EmailDelivery.recipient_id == actors["admin"].id)).all()
        assert len(rows) == 1 and rows[0].state == "sent"


def test_digest_revocation_blocks_and_data_unknown_never_retries(client, headers, actors, project, monkeypatch):
    attempts = _smtp(monkeypatch, unknown=True, security="starttls")
    conversation = _ok(client.post(f"/v1/projects/{project['id']}/conversations",
        json={"kind": "private", "title": "Never email this title", "principal_ids": [actors["editor"].id]},
        headers=headers("viewer")))
    _ok(client.post(f"/v1/conversations/{conversation['id']}/messages",
        json={"client_message_id": "digest-private", "body": "Never email this message"},
        headers=headers("viewer")))
    _dispatch()
    _ok(client.put("/v1/notifications/email-preference", json={"enabled": True},
                   headers=headers("editor", revision=0)))
    _member(client, headers, actors, project, "editor", "editor", active=False)
    assert _deliver(actors["editor"].id)["status"] == "no_visible_items"
    assert attempts == []
    _member(client, headers, actors, project, "editor", "editor", active=True)
    first = _deliver(actors["editor"].id)
    assert first["status"] == "unknown"
    again = _deliver(actors["editor"].id)
    assert again["status"] == "unknown" and again["replayed"] is True
    assert len(attempts) == 1
    body = BytesParser(policy=policy.default).parsebytes(attempts[0]["content"]).get_content()
    assert "Never email" not in body and conversation["id"] not in body
    with SessionLocal() as db:
        row = db.scalar(select(EmailDelivery).where(EmailDelivery.recipient_id == actors["editor"].id))
        assert row.state == "unknown" and row.error_code == "smtp_data_unknown"

"""Opt-in daily digests with a durable, conservative SMTP side-effect ledger."""

import hashlib
from datetime import date
from uuid import UUID

from sqlalchemy import or_, select, text

from fde.access.service import authorize, filter_projects
from fde.core.config import settings
from fde.core.db import SessionLocal, new_id, utcnow
from fde.core.errors import Problem
from fde.identity.service import get_actor, verified_email
from fde.notifications.email_models import EmailDelivery, EmailPreference
from fde.notifications.models import Notification
from fde.notifications.smtp import SMTPAdapter, build_message, configured, mailbox
from fde.processing.service import storage_effect


def _lock(db, key):
    number = int(hashlib.sha256(key.encode()).hexdigest()[:16], 16) - (1 << 63)
    db.execute(text("SELECT pg_advisory_xact_lock(:key)"), {"key": number})


def _preference(db, principal_id, *, lock=False):
    query = select(EmailPreference).where(EmailPreference.principal_id == principal_id)
    if lock:
        query = query.with_for_update()
    return db.scalar(query.execution_options(populate_existing=True))


def delivery_status(db, principal_id):
    if not settings.email_digest_enabled:
        return "disabled"
    if not configured():
        return "not_configured"
    preference = _preference(db, principal_id)
    return "ready" if preference and preference.enabled else "opted_out"


def _preference_result(db, principal_id, row):
    return {"enabled": bool(row and row.enabled), "revision": row.revision if row else 0,
            "consented_at": row.consented_at.isoformat() if row and row.consented_at else None,
            "frequency": "daily", "timezone": "UTC", "delivery_status": delivery_status(db, principal_id)}


def preference(ctx, surface):
    ctx.require("private.read", owner_id=ctx.actor.id)
    expected = "portal" if ctx.actor.kind == "customer" else "internal"
    if expected != surface:
        raise Problem(403, "notification_surface_mismatch", "通知入口与身份不匹配")
    return _preference_result(ctx.db, ctx.actor.id, _preference(ctx.db, ctx.actor.id))


def set_preference(ctx, surface, enabled):
    ctx.require("private.edit", owner_id=ctx.actor.id)
    expected = "portal" if ctx.actor.kind == "customer" else "internal"
    if expected != surface:
        raise Problem(403, "notification_surface_mismatch", "通知入口与身份不匹配")
    if enabled:
        verified_email(ctx.db, ctx.actor.id)
    _lock(ctx.db, "email-preference:" + ctx.actor.id)
    row = _preference(ctx.db, ctx.actor.id, lock=True)
    if row is None:
        supplied = ctx.request.headers.get("if-match")
        if supplied is None:
            raise Problem(428, "revision_required", "首次设置也需要 If-Match: 0")
        if supplied.strip('"') != "0":
            raise Problem(409, "revision_conflict", "偏好修订号不匹配", current_revision=0)
        row = EmailPreference(principal_id=ctx.actor.id, enabled=enabled,
                              consented_at=utcnow() if enabled else None)
        ctx.db.add(row)
    else:
        ctx.version(row)
        if enabled and not row.enabled:
            row.consented_at = utcnow()
        row.enabled = enabled
        row.revision += 1
    ctx.db.flush()
    ctx.audit("notification.email_preference_changed", None, row.id, {"enabled": enabled})
    ctx.emit("notification.email_preference_changed", None, row.id, row.revision,
             audience="private", owner_id=ctx.actor.id)
    return _preference_result(ctx.db, ctx.actor.id, row)


def email_digest_recipients(db, after=None, limit=100):
    if not 1 <= limit <= 100:
        raise Problem(422, "digest_page_limit", "摘要收件人页大小必须在 1–100 之间")
    if not settings.email_digest_enabled:
        return {"items": [], "next_cursor": None}
    query = select(EmailPreference.principal_id).where(EmailPreference.enabled.is_(True))
    if after:
        query = query.where(EmailPreference.principal_id > after)
    ids = list(db.scalars(query.order_by(EmailPreference.principal_id).limit(limit + 1)))
    return {"items": [{"recipient_id": value} for value in ids[:limit]],
            "next_cursor": ids[limit - 1] if len(ids) > limit else None}


def _current_counts(db, actor, locked_projects=None):
    from fde.notifications.service import _check_notification

    surface = "portal" if actor.kind == "customer" else "internal"
    pending = or_(Notification.read_at.is_(None),
                  Notification.requires_action.is_(True) & Notification.resolved_at.is_(None))
    base = [Notification.recipient_id == actor.id, Notification.surface == surface, pending]
    if locked_projects is None:
        candidates = set(db.scalars(select(Notification.project_id).where(*base).distinct()))
        allowed = set(filter_projects(db, actor, "portal.read" if surface == "portal" else "project.read"))
        locked_projects = sorted(candidates & allowed)
        # Global order: project policies -> preference/identity -> runtime/job -> transport.
        db.info["write"] = True
        for project_id in locked_projects:
            authorize(db, actor, "portal.read" if surface == "portal" else "project.read", project_id)
    unread_count = open_todo_count = 0
    for row in db.scalars(select(Notification).where(*base, Notification.project_id.in_(locked_projects))):
        previous = len(db.info.get("guards", []))
        try:
            _check_notification(db, actor, row)
        except Problem:
            del db.info.setdefault("guards", [])[previous:]
            continue
        unread_count += int(row.read_at is None)
        open_todo_count += int(row.requires_action and row.resolved_at is None)
    return {"unread_count": unread_count, "open_todo_count": open_todo_count}, locked_projects


def maintenance_email(db, payload):
    """One recipient per job. DATA uncertainty is terminal for this UTC-day window."""
    if not settings.email_digest_enabled:
        return {"status": "disabled"}
    if not configured():
        return {"status": "not_configured"}
    try:
        recipient_id = str(UUID(payload["recipient_id"]))
        window_date = date.fromisoformat(payload["window_date"])
    except (KeyError, ValueError, TypeError):
        raise Problem(422, "digest_payload_invalid", "摘要作业需要收件人标识与 UTC 日期") from None
    if window_date != utcnow().date():
        return {"status": "expired_window"}
    _lock(db, f"email-digest:{recipient_id}:{window_date.isoformat()}")
    initial = _preference(db, recipient_id)
    if not initial or not initial.enabled:
        return {"status": "opted_out"}
    try:
        actor = get_actor(db, recipient_id)
        counts, projects = _current_counts(db, actor)
    except Problem as exc:
        if exc.status in {401, 403, 404}:
            return {"status": "recipient_unavailable"}
        raise
    preference_row = _preference(db, recipient_id, lock=True)
    if not preference_row or not preference_row.enabled:
        return {"status": "opted_out"}
    if not any(counts.values()):
        return {"status": "no_visible_items"}
    try:
        current_identity = verified_email(db, recipient_id, lock=True)
        recipient = mailbox(current_identity["email"])
        sender = mailbox(settings.smtp_from_address)
    except (Problem, ValueError, UnicodeError):
        return {"status": "verified_email_unavailable"}

    with storage_effect(db):
        # The identity/preference and contributing project rows remain locked until commit.
        if not _preference(db, recipient_id, lock=True).enabled:
            return {"status": "opted_out"}
        current_identity = verified_email(db, recipient_id, lock=True)
        if mailbox(current_identity["email"]) != recipient:
            return {"status": "identity_changed"}
        counts, _ = _current_counts(db, actor, projects)
        if not any(counts.values()):
            return {"status": "no_visible_items"}
        delivery_id = new_id()
        message_id = f"<fde-digest-{delivery_id}@{sender.rsplit('@', 1)[1]}>"
        message = build_message(recipient, sender, message_id, **counts)
        # Commit the intent outside the workflow transaction before entering SMTP.
        # A crash or later worker rollback must not erase evidence of a possible send.
        with SessionLocal.begin() as ledger:
            prior = ledger.scalar(select(EmailDelivery).where(
                EmailDelivery.recipient_id == recipient_id, EmailDelivery.window_date == window_date))
            if prior:
                if prior.state == "sending":
                    prior.state, prior.error_code, prior.completed_at = "unknown", "delivery_interrupted", utcnow()
                    prior.revision += 1
                return {"status": prior.state, "delivery_id": prior.id, "replayed": True}
            ledger.add(EmailDelivery(id=delivery_id, recipient_id=recipient_id,
                window_date=window_date, state="unknown", error_code="awaiting_smtp_result", generation=settings.deployment_generation,
                preference_revision=preference_row.revision,
                recipient_hash=hashlib.sha256(recipient.encode()).hexdigest(), message_id=message_id, **counts))
        try:
            outcome = SMTPAdapter().deliver(recipient, message)
            state, error_code = outcome.state, outcome.error_code
        except Problem:
            state, error_code = "failed", "smtp_configuration_invalid"
        except Exception:
            # An adapter exception after intent persistence is conservatively unknown.
            state, error_code = "unknown", "smtp_adapter_result_unknown"
        with SessionLocal.begin() as ledger:
            row = ledger.get(EmailDelivery, delivery_id)
            row.state, row.error_code, row.completed_at = state, error_code, utcnow()
            row.revision += 1
        return {"status": state, "delivery_id": delivery_id, "replayed": False}

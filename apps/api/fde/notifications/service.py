from datetime import datetime, timedelta

from sqlalchemy import delete, func, or_, select, text
from sqlalchemy.dialects.postgresql import insert

from fde.access.service import authorize, notification_recipients, revision
from fde.core.config import settings
from fde.core.db import new_id, utcnow
from fde.core.errors import Problem
from fde.notifications.models import EventLog, EventState, Notification, Outbox

NOTICE_RULES = {
    "requirement.submission_received": ("submission_received", "submission", {"owner"}),
    "portal.progress_published": ("progress_published", "project", {"customer_submitter", "customer_confirmer"}),
    "portal.requirement_published": ("requirement_published", "requirement", {"customer_confirmer"}),
    "portal.requirement_confirmed": ("requirement_confirmed", "requirement", {"owner"}),
    "portal.release_published": ("release_published", "release", {"customer_submitter", "customer_confirmer"}),
    "portal.release_decided": ("release_decided", "release", {"owner"}),
    "portal.material_requested": ("material_requested", "material_request", {"customer_submitter", "customer_confirmer"}),
    "message.created": ("message_received", "message", None),
}
NOTICE_TEXT = {
    "submission_received": "有新提交待处理",
    "progress_published": "项目进度已更新",
    "requirement_published": "有需求版本需要查看和确认",
    "requirement_confirmed": "客户已确认需求版本",
    "release_published": "有固定交付可供查看和验收",
    "release_decided": "客户已提交交付验收结果",
    "material_requested": "有新的材料请求",
    "message_received": "你有一条新消息",
}
OWNER_NOTICES = {"submission_received", "requirement_confirmed", "release_decided"}


def emit(db, actor, type, project_id, object_id, object_version, *, payload=None,
         audience="internal", owner_id=None, participants=None):
    # Serialize outbox-producing commits. source_order is assigned only after this lock,
    # so a later source order can never become visible before an earlier transaction.
    db.execute(text("SELECT pg_advisory_xact_lock(892133)"))
    envelope = {"event_id": new_id(), "type": type, "schema_version": 1,
                "actor": actor.id, "project": project_id, "object_id": object_id,
                "object_version": object_version, "audience": audience,
                "owner_id": owner_id, "participants": participants or [],
                "policy_revision": revision(db, project_id) if project_id else 0,
                "occurred_at": utcnow().isoformat(),
                "correlation_id": db.info.get("correlation_id", new_id()),
                "idempotency_key": db.info.get("idempotency_key"), "payload": payload or {}}
    db.add(Outbox(id=envelope["event_id"], envelope=envelope))
    db.flush()


def dispatch_batch(db, limit=200):
    from fde.processing.service import check_generation

    if not db.scalar(text("SELECT pg_try_advisory_xact_lock(892134)")):
        return 0
    check_generation(db)
    state = db.scalar(select(EventState).where(EventState.id == 1).with_for_update())
    rows = list(db.scalars(select(Outbox).order_by(Outbox.source_order).limit(limit)))
    for row in rows:
        state.last_position += 1
        envelope = {**row.envelope, "position": state.last_position}
        db.add(EventLog(position=state.last_position, event_id=row.id,
                        project_id=envelope["project"], envelope=envelope))
        _deliver_notifications(db, envelope)
        db.delete(row)
    if rows:
        db.execute(text("SELECT pg_notify('fde_events', :position)"),
                   {"position": str(state.last_position)})
    return len(rows)


def validate_cursor(db, position):
    state = db.get(EventState, 1)
    if position < 0 or position > state.last_position:
        raise Problem(400, "invalid_cursor", "事件游标无效")
    if position < state.floor_position:
        raise Problem(410, "cursor_expired", "游标已过期，请重新获取基线",
                      floor_position=state.floor_position)


def visible(db, actor, envelope, portal=False):
    if (envelope["audience"] == "private" and envelope["project"]
            and envelope["policy_revision"] != revision(db, envelope["project"])):
        return False
    if envelope.get("participants") and actor.id not in envelope["participants"]:
        return False
    if portal and envelope["audience"] == "internal":
        return False
    try:
        action = "portal.read" if portal else "project.read"
        if not envelope["project"]:
            action = "private.read"
        authorize(db, actor, action, envelope["project"], audience=envelope["audience"],
                  owner_id=envelope.get("owner_id"), participants=envelope.get("participants"))
        return True
    except Problem:
        return False


def prune_events(db):
    db.execute(text("SELECT pg_advisory_xact_lock(892134)"))
    state = db.scalar(select(EventState).where(EventState.id == 1).with_for_update())
    threshold = utcnow() - timedelta(days=settings.event_retention_days)
    floor = db.scalar(select(func.max(EventLog.position)).where(EventLog.created_at < threshold))
    if floor:
        db.execute(delete(EventLog).where(EventLog.position <= floor))
        state.floor_position = max(state.floor_position, floor)


def _check_notification(db, actor, row):
    """Recheck the current source audience, not just its historical event envelope."""
    expected_surface = "portal" if actor.kind == "customer" else "internal"
    if row.recipient_id != actor.id or row.surface != expected_surface or row.code not in NOTICE_TEXT:
        raise Problem(404, "notification_not_found", "通知不存在或不再可见")
    authorize(db, actor, "private.read", row.project_id,
              audience="private", owner_id=row.recipient_id)
    if row.participants and actor.id not in row.participants:
        raise Problem(404, "notification_not_found", "通知不存在或不再可见")
    if row.code in OWNER_NOTICES:
        if not notification_recipients(db, row.project_id, roles={"owner"}, principal_ids=[actor.id]):
            raise Problem(404, "notification_not_found", "通知不再属于当前负责人")
        authorize(db, actor, "project.manage", row.project_id)
    if row.code == "message_received":
        from fde.conversations.service import notification_target

        target = notification_target(db, actor, row.target_id)
        if target["project_id"] != row.project_id or target["deleted"]:
            raise Problem(404, "notification_not_found", "消息通知不再可见")
    elif row.code == "release_published":
        from fde.delivery.service import portal_release

        target = portal_release(db, actor, row.target_id)
        if target["project_id"] != row.project_id:
            raise Problem(404, "notification_not_found", "交付通知不再可见")
    elif row.code == "requirement_published":
        from fde.delivery.service import portal_requirement

        authorize(db, actor, "portal.confirm", row.project_id)
        target = portal_requirement(db, actor, row.target_id)
        if target["project_id"] != row.project_id or target["state"] != "pending_confirmation":
            raise Problem(404, "notification_not_found", "该需求版本不再等待确认")
    elif row.code == "material_requested":
        from fde.delivery.service import validate_material_request

        validate_material_request(db, actor, row.project_id, row.target_id)
    elif row.code == "progress_published":
        from fde.delivery.service import portal_project

        portal_project(db, actor, row.project_id)


def _deliver_notifications(db, envelope):
    from fde.identity.service import get_actor

    rule = NOTICE_RULES.get(envelope["type"])
    if rule is None or not envelope["project"]:
        return
    code, target_type, roles = rule
    # Owners have their own internal authorization to confirmations and acceptances;
    # the customer event's explicit audience is used only for customer-facing notices.
    participants = [] if code in OWNER_NOTICES else envelope.get("participants", [])
    if code == "message_received" and not participants:
        return
    recipients = notification_recipients(
        db, envelope["project"], roles=roles,
        principal_ids=participants if participants else None,
    )
    for recipient in recipients:
        if recipient["id"] == envelope["actor"]:
            continue
        values = {
            "id": new_id(), "event_id": envelope["event_id"],
            "event_position": envelope["position"], "recipient_id": recipient["id"],
            "project_id": envelope["project"],
            "surface": "portal" if recipient["kind"] == "customer" else "internal",
            "code": code, "target_type": target_type, "target_id": envelope["object_id"],
            "participants": participants, "occurred_at": datetime.fromisoformat(envelope["occurred_at"]),
            "requires_action": code == "submission_received",
        }
        try:
            _check_notification(db, get_actor(db, recipient["id"]), Notification(**values))
        except Problem:
            continue
        db.execute(insert(Notification).values(**values).on_conflict_do_nothing(
            constraint="notification_event_recipient"))


def _notification_dict(row):
    return {
        "id": row.id, "revision": row.revision, "code": row.code,
        "text": NOTICE_TEXT[row.code], "project_id": row.project_id,
        "target": {"type": row.target_type, "id": row.target_id},
        "occurred_at": row.occurred_at.isoformat(),
        "read_at": row.read_at.isoformat() if row.read_at else None,
        "requires_action": row.requires_action,
        "resolved_at": row.resolved_at.isoformat() if row.resolved_at else None,
    }


def _visible_notification_rows(db, actor, query):
    # Scan recipient-only chunks so revoked rows neither leak nor consume page slots.
    after = None
    while True:
        statement = query.order_by(Notification.id).limit(200)
        if after:
            statement = statement.where(Notification.id > after)
        rows = db.scalars(statement).all()
        for row in rows:
            try:
                _check_notification(db, actor, row)
            except Problem:
                continue
            yield row
        if len(rows) < 200:
            break
        after = rows[-1].id


def _notification_page(ctx, query, limit):
    rows = []
    for row in _visible_notification_rows(ctx.db, ctx.actor, query):
        rows.append(row)
        if len(rows) > limit:
            break
    return {"items": [_notification_dict(row) for row in rows[:limit]],
            "next_cursor": rows[limit - 1].id if len(rows) > limit else None}


def list_notifications(ctx, after=None, limit=50, unread_only=False):
    ctx.require("private.read", owner_id=ctx.actor.id)
    if ctx.actor.kind != "internal":
        raise Problem(403, "internal_only", "此入口仅供内部成员使用")
    query = select(Notification).where(Notification.recipient_id == ctx.actor.id,
                                       Notification.surface == "internal")
    if after:
        query = query.where(Notification.id > after)
    if unread_only:
        query = query.where(Notification.read_at.is_(None))
    return _notification_page(ctx, query, limit)


def list_portal_notifications(ctx, after=None, limit=50, unread_only=False):
    ctx.require("private.read", owner_id=ctx.actor.id)
    if ctx.actor.kind != "customer":
        raise Problem(403, "customer_role_required", "此入口仅供客户使用")
    query = select(Notification).where(Notification.recipient_id == ctx.actor.id,
                                       Notification.surface == "portal")
    if after:
        query = query.where(Notification.id > after)
    if unread_only:
        query = query.where(Notification.read_at.is_(None))
    return _notification_page(ctx, query, limit)


def _recipient_notification(ctx, notification_id, surface, *, lock=False):
    query = select(Notification).where(Notification.id == notification_id,
        Notification.recipient_id == ctx.actor.id, Notification.surface == surface)
    if lock:
        query = query.with_for_update()
    row = ctx.db.scalar(query.execution_options(populate_existing=lock))
    if row is None:
        raise Problem(404, "notification_not_found", "通知不存在或不再可见")
    _check_notification(ctx.db, ctx.actor, row)
    return row


def get_notification(ctx, notification_id, surface):
    return _notification_dict(_recipient_notification(ctx, notification_id, surface))


def read_notification(ctx, notification_id, surface):
    row = _recipient_notification(ctx, notification_id, surface, lock=True)
    ctx.require("private.edit", row.project_id, audience="private", owner_id=ctx.actor.id)
    ctx.version(row)
    if row.read_at is None:
        row.read_at = utcnow()
        row.revision += 1
        ctx.audit("notification.read", row.project_id, row.id)
        ctx.emit("notification.read", row.project_id, row.id, row.revision,
                 audience="private", owner_id=ctx.actor.id, participants=[ctx.actor.id])
    return _notification_dict(row)


def resolve_notification(ctx, notification_id):
    row = _recipient_notification(ctx, notification_id, "internal", lock=True)
    ctx.require("private.edit", row.project_id, audience="private", owner_id=ctx.actor.id)
    ctx.version(row)
    if not row.requires_action:
        raise Problem(409, "notification_not_a_todo", "这条通知不是负责人待办")
    if row.resolved_at is None:
        row.resolved_at = utcnow()
        row.revision += 1
        ctx.audit("notification.resolved", row.project_id, row.id)
        ctx.emit("notification.resolved", row.project_id, row.id, row.revision,
                 audience="private", owner_id=ctx.actor.id, participants=[ctx.actor.id])
    return _notification_dict(row)


def notification_summary(ctx, surface):
    from fde.notifications.email import delivery_status

    ctx.require("private.read", owner_id=ctx.actor.id)
    expected = "portal" if ctx.actor.kind == "customer" else "internal"
    if surface != expected:
        raise Problem(403, "notification_surface_mismatch", "通知入口与身份不匹配")
    query = select(Notification).where(Notification.recipient_id == ctx.actor.id,
        Notification.surface == surface,
        or_(Notification.read_at.is_(None),
            Notification.requires_action.is_(True) & Notification.resolved_at.is_(None)))
    counts = {}
    for row in _visible_notification_rows(ctx.db, ctx.actor, query):
        count = counts.setdefault(row.code, {"code": row.code, "text": NOTICE_TEXT[row.code],
                                             "unread_count": 0, "open_todo_count": 0})
        count["unread_count"] += int(row.read_at is None)
        count["open_todo_count"] += int(row.requires_action and row.resolved_at is None)
    groups = [counts[code] for code in sorted(counts)]
    return {"unread_count": sum(item["unread_count"] for item in groups),
            "open_todo_count": sum(item["open_todo_count"] for item in groups),
            "groups": groups, "email_delivery": delivery_status(ctx.db, ctx.actor.id)}

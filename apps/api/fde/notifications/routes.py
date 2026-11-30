import asyncio
import json
from uuid import UUID

from fastapi import Depends, Query, Request
from fastapi.responses import StreamingResponse
from sqlalchemy import select

from fde.access.service import filter_projects, revision
from fde.core.api import Context, Router, Schema, get_context, permission
from fde.core.db import SessionLocal
from fde.core.errors import Problem
from fde.core.openapi import SSE_RESPONSES
from fde.core.responses import Page
from fde.identity.service import resolve_actor
from fde.notifications import service
from fde.notifications.models import EventLog, EventState
from fde.notifications.responses import (
    EmailPreferenceOutput,
    EventBaselineOutput,
    EventFeedOutput,
    NotificationOutput,
    NotificationSummaryOutput,
)
from fde.notifications.service import validate_cursor, visible

router = Router(tags=["events"])
wakeup = asyncio.Event()


def snapshot(db, actor, portal):
    ids = filter_projects(db, actor, "portal.read" if portal else "project.read")
    return sorted((id, revision(db, id)) for id in ids)


def read_batch(request, cursor, portal):
    with SessionLocal() as db:
        actor = resolve_actor(request, db)
        validate_cursor(db, cursor)
        policy = snapshot(db, actor, portal)
        rows = list(db.scalars(select(EventLog).where(EventLog.position > cursor)
                               .order_by(EventLog.position).limit(200)))
        for row in rows:
            event = row.envelope
            was_participant = actor.id == event.get("owner_id") or actor.id in event.get("participants", [])
            if (event["audience"] == "private" and was_participant and event["project"]
                    and event["policy_revision"] != revision(db, event["project"])):
                raise Problem(410, "audience_cursor_expired", "会话受众已变化，请重新获取基线与当前可见历史")
        events = [row.envelope for row in rows if visible(db, actor, row.envelope, portal)]
        return policy, events, rows[-1].position if rows else cursor


def make_stream(request, ctx, portal):
    value = request.headers.get("last-event-id", request.query_params.get("cursor", "0"))
    try:
        cursor = int(value)
    except ValueError:
        raise Problem(400, "invalid_cursor", "事件游标必须是整数") from None
    validate_cursor(ctx.db, cursor)
    initial = snapshot(ctx.db, ctx.actor, portal)

    async def stream():
        nonlocal cursor
        last_heartbeat = asyncio.get_running_loop().time()
        while not await request.is_disconnected():
            try:
                current, events, next_cursor = await asyncio.to_thread(read_batch, request, cursor, portal)
            except Problem:
                yield "event: authorization_changed\ndata: {}\n\n"
                return
            if current != initial:
                yield "event: authorization_changed\ndata: {}\n\n"
                return
            for event in events:
                yield f"id: {event['position']}\nevent: {event['type']}\ndata: {json.dumps(event, ensure_ascii=False)}\n\n"
            if next_cursor > cursor:
                cursor = next_cursor
                yield f"id: {cursor}\nevent: cursor\ndata: {{}}\n\n"
                continue
            now = asyncio.get_running_loop().time()
            if now - last_heartbeat >= 25:
                yield ": heartbeat\n\n"
                last_heartbeat = now
            wakeup.clear()
            try:
                await asyncio.wait_for(wakeup.wait(), timeout=1)
            except TimeoutError:
                pass

    return StreamingResponse(stream(), media_type="text/event-stream", headers={
        "Cache-Control": "no-store", "X-Accel-Buffering": "no"})


@router.get("/v1/events", response_model=None, response_class=StreamingResponse, responses=SSE_RESPONSES, openapi_extra=permission("project.read", "event"))
def events(request: Request, ctx: Context = Depends(get_context)):
    return make_stream(request, ctx, False)


@router.get("/v1/portal/events", response_model=None, response_class=StreamingResponse, responses=SSE_RESPONSES, openapi_extra=permission("portal.read", "event"))
def portal_events(request: Request, ctx: Context = Depends(get_context)):
    return make_stream(request, ctx, True)


@router.get("/v1/events/feed", response_model=EventFeedOutput, response_model_exclude_unset=True, openapi_extra=permission("project.read", "event"))
def feed(request: Request, cursor: int = 0, ctx: Context = Depends(get_context)):
    _, items, next_cursor = read_batch(request, cursor, False)
    return {"items": items, "cursor": next_cursor}


@router.get("/v1/events/baseline", response_model=EventBaselineOutput, response_model_exclude_unset=True, openapi_extra=permission("project.read", "event"))
def baseline(ctx: Context = Depends(get_context)):
    return {"cursor": ctx.db.get(EventState, 1).last_position,
            "projects": filter_projects(ctx.db, ctx.actor)}


@router.get("/v1/portal/events/baseline", response_model=EventBaselineOutput, response_model_exclude_unset=True, openapi_extra=permission("portal.read", "event"))
def portal_baseline(ctx: Context = Depends(get_context)):
    return {"cursor": ctx.db.get(EventState, 1).last_position,
            "projects": filter_projects(ctx.db, ctx.actor, "portal.read")}


@router.get("/v1/notifications", response_model=Page[NotificationOutput], response_model_exclude_unset=True, openapi_extra=permission("private.read", "notification"))
def notifications(after: UUID | None = None, limit: int = Query(50, ge=1, le=100),
                  unread_only: bool = False, ctx: Context = Depends(get_context)):
    return service.list_notifications(ctx, str(after) if after else None, limit, unread_only)


@router.get("/v1/notifications/summary", response_model=NotificationSummaryOutput, response_model_exclude_unset=True, openapi_extra=permission("private.read", "notification"))
def notification_summary(ctx: Context = Depends(get_context)):
    return service.notification_summary(ctx, "internal")


class EmailPreferenceInput(Schema):
    enabled: bool


@router.get("/v1/notifications/email-preference", response_model=EmailPreferenceOutput, response_model_exclude_unset=True, openapi_extra=permission("private.read", "email_preference"))
def email_preference(ctx: Context = Depends(get_context)):
    from fde.notifications.email import preference

    return preference(ctx, "internal")


@router.put("/v1/notifications/email-preference", response_model=EmailPreferenceOutput, response_model_exclude_unset=True, openapi_extra=permission("private.edit", "email_preference"))
def change_email_preference(body: EmailPreferenceInput, ctx: Context = Depends(get_context)):
    from fde.notifications.email import set_preference

    return set_preference(ctx, "internal", body.enabled)


@router.get("/v1/notifications/{notification_id}", response_model=NotificationOutput, response_model_exclude_unset=True, openapi_extra=permission("private.read", "notification"))
def notification(notification_id: str, ctx: Context = Depends(get_context)):
    return service.get_notification(ctx, notification_id, "internal")


@router.post("/v1/notifications/{notification_id}/read", response_model=NotificationOutput, response_model_exclude_unset=True, openapi_extra=permission("private.edit", "notification"))
def read_notification(notification_id: str, ctx: Context = Depends(get_context)):
    return service.read_notification(ctx, notification_id, "internal")


@router.post("/v1/notifications/{notification_id}/resolve", response_model=NotificationOutput, response_model_exclude_unset=True, openapi_extra=permission("private.edit", "notification"))
def resolve_notification(notification_id: str, ctx: Context = Depends(get_context)):
    return service.resolve_notification(ctx, notification_id)


@router.get("/v1/portal/notifications", response_model=Page[NotificationOutput], response_model_exclude_unset=True, openapi_extra=permission("private.read", "portal_notification"))
def portal_notifications(after: UUID | None = None, limit: int = Query(50, ge=1, le=100),
                         unread_only: bool = False, ctx: Context = Depends(get_context)):
    return service.list_portal_notifications(ctx, str(after) if after else None, limit, unread_only)


@router.get("/v1/portal/notifications/summary", response_model=NotificationSummaryOutput, response_model_exclude_unset=True, openapi_extra=permission("private.read", "portal_notification"))
def portal_notification_summary(ctx: Context = Depends(get_context)):
    return service.notification_summary(ctx, "portal")


@router.get("/v1/portal/notifications/email-preference", response_model=EmailPreferenceOutput, response_model_exclude_unset=True, openapi_extra=permission("private.read", "email_preference"))
def portal_email_preference(ctx: Context = Depends(get_context)):
    from fde.notifications.email import preference

    return preference(ctx, "portal")


@router.put("/v1/portal/notifications/email-preference", response_model=EmailPreferenceOutput, response_model_exclude_unset=True, openapi_extra=permission("private.edit", "email_preference"))
def portal_change_email_preference(body: EmailPreferenceInput, ctx: Context = Depends(get_context)):
    from fde.notifications.email import set_preference

    return set_preference(ctx, "portal", body.enabled)


@router.get("/v1/portal/notifications/{notification_id}", response_model=NotificationOutput, response_model_exclude_unset=True, openapi_extra=permission("private.read", "portal_notification"))
def portal_notification(notification_id: str, ctx: Context = Depends(get_context)):
    return service.get_notification(ctx, notification_id, "portal")


@router.post("/v1/portal/notifications/{notification_id}/read", response_model=NotificationOutput, response_model_exclude_unset=True, openapi_extra=permission("private.edit", "portal_notification"))
def portal_read_notification(notification_id: str, ctx: Context = Depends(get_context)):
    return service.read_notification(ctx, notification_id, "portal")

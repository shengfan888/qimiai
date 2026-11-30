"""Durable, generation-fenced maintenance with explicitly enabled email digests."""
import argparse
import logging
import signal
import threading
from datetime import UTC, datetime

from sqlalchemy import text

from fde.core.config import settings
from fde.core.db import SessionLocal, load_models
from fde.processing.service import check_generation, enqueue

SYSTEM_ACTOR = "00000000-0000-7000-8000-000000000001"
KINDS = ("assets", "uploads", "sync", "events", "identity")
log = logging.getLogger(__name__)


def schedule_due(db, *, now=None):
    check_generation(db, external=True)
    if not db.scalar(text("SELECT pg_try_advisory_xact_lock(892135)")):
        return []
    window = (now or datetime.now(UTC)).astimezone(UTC).strftime("%Y-%m-%dT%H")
    kinds = (*KINDS, "email_scan") if settings.email_digest_enabled else KINDS
    return [enqueue(db, kind=f"maintenance.{kind}", project_id=None,
                    actor_id=SYSTEM_ACTOR, payload={"window": window, "after": None},
                    idempotency_key=f"{window}:first", queue="maintenance")
            for kind in kinds]


def handle_job(db, job):
    check_generation(db, external=True)
    if job["actor_id"] != SYSTEM_ACTOR:
        from fde.core.errors import Problem
        raise Problem(403, "maintenance_actor", "维护作业须由受控调度器产生")
    kind, payload = job["kind"], job["payload"]
    if kind == "maintenance.assets":
        from fde.assets.service import maintain_lifecycle
        result = maintain_lifecycle(db, limit=100, after=payload.get("after"))
    elif kind == "maintenance.uploads":
        from fde.assets.service import expire_uploads
        result = expire_uploads(db, limit=100)
    elif kind == "maintenance.sync":
        from fde.sync.service import prune_all
        result = prune_all(db, limit=100, after=payload.get("after"))
    elif kind == "maintenance.events":
        from fde.notifications.service import prune_events
        prune_events(db)
        result = {"status": "pruned"}
    elif kind == "maintenance.identity":
        from fde.identity.service import prune_ephemeral
        result = prune_ephemeral(db)
    elif kind == "maintenance.email_scan":
        from fde.notifications.email import email_digest_recipients
        result = email_digest_recipients(db, limit=100, after=payload.get("after"))
        day = payload["window"][:10]
        for recipient in result["items"]:
            recipient_id = recipient["recipient_id"]
            enqueue(db, kind="maintenance.email_digest", project_id=None,
                    actor_id=SYSTEM_ACTOR, payload={"recipient_id": recipient_id, "window_date": day},
                    idempotency_key=f"email:{recipient_id}:{day}", queue="maintenance", max_attempts=1)
    elif kind == "maintenance.email_digest":
        from fde.notifications.email import maintenance_email
        result = maintenance_email(db, payload)
    else:
        from fde.core.errors import Problem
        raise Problem(422, "maintenance_kind", "未知维护作业")
    cursor = result.get("next_cursor")
    if result.get("has_more") and not cursor:
        cursor = str(int(payload.get("after") or "0") + 1)
    if cursor:
        enqueue(db, kind=kind, project_id=None, actor_id=SYSTEM_ACTOR,
                payload={"window": payload["window"], "after": cursor}, queue="maintenance",
                idempotency_key=f"{payload['window']}:{cursor}")
    from types import SimpleNamespace

    from fde.audit.service import record
    from fde.notifications.service import emit
    system = SimpleNamespace(id=SYSTEM_ACTOR, kind="system", is_admin=False)
    for event in result.pop("events", []):
        emit(db, system, **event)
        record(db, system, event["type"], event["project_id"], event["object_id"])
    return result


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--once", action="store_true")
    args = parser.parse_args()
    load_models()
    stop = threading.Event()
    signal.signal(signal.SIGTERM, lambda *_: stop.set())
    signal.signal(signal.SIGINT, lambda *_: stop.set())
    while not stop.is_set():
        try:
            with SessionLocal.begin() as db:
                schedule_due(db)
        except Exception:
            log.error("maintenance_schedule_failed")
            if args.once:
                raise
        if args.once:
            return
        stop.wait(60)


if __name__ == "__main__":
    main()

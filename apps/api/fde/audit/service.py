from fde.audit.models import AuditRecord

FORBIDDEN = {"token", "password", "secret", "content", "body", "prompt", "output", "terminal"}


def record(db, actor, action, project_id, object_id, details=None):
    details = details or {}
    if any(key.lower() in FORBIDDEN for key in details):
        raise ValueError("Audit records must contain metadata only")
    db.add(AuditRecord(actor_id=actor.id, action=action, project_id=project_id,
                       object_id=object_id, details=details,
                       correlation_id=db.info.get("correlation_id")))

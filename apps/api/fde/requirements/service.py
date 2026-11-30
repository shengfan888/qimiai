import hashlib
import json

from sqlalchemy import select

from fde.access import service as access
from fde.core.api import serialize
from fde.core.errors import Problem
from fde.requirements.models import (
    Clarification,
    Confirmation,
    MaterialRequest,
    Requirement,
    RequirementVersion,
    ScopeChange,
    Submission,
    Task,
)

SUBMISSION_FIELDS = [
    "id",
    "revision",
    "project_id",
    "author_id",
    "title",
    "body",
    "asset_version_ids",
    "duplicate_of",
    "material_request_id",
    "origin",
    "created_at",
]
REQUIREMENT_FIELDS = [
    "id",
    "revision",
    "project_id",
    "requirement_id",
    "version",
    "title",
    "description",
    "state",
    "submission_id",
    "evidence",
    "source_run_id",
    "created_by",
    "created_at",
]
TASK_FIELDS = [
    "id",
    "revision",
    "project_id",
    "requirement_version_id",
    "title",
    "description",
    "state",
    "blocked_reason",
    "assignee_id",
    "asset_version_ids",
    "commits",
    "source_run_id",
    "created_at",
]
SCOPE_FIELDS = [
    "id",
    "revision",
    "project_id",
    "from_version_id",
    "to_version_id",
    "reason",
    "evidence",
    "state",
    "decided_by",
    "created_at",
]


def changed(ctx, row, event):
    ctx.db.flush()
    ctx.audit(event, row.project_id, row.id)
    ctx.emit(event, row.project_id, row.id, row.revision)


def _versions(ctx, project_id, version_ids):
    from fde.assets.service import get_version

    for version_id in version_ids:
        version = get_version(ctx.db, ctx.actor, version_id)
        if version["project_id"] != project_id:
            raise Problem(422, "cross_project_reference", "Attachment must belong to this project")


def create_submission(ctx, project_id, data, *, portal=False):
    from fde.delivery import service as delivery
    from fde.projects.service import get_project

    ctx.require("portal.submit" if portal else "project.edit", project_id)
    if portal:
        delivery.portal_project(ctx.db, ctx.actor, project_id)
    else:
        get_project(ctx.db, project_id)
    if not portal:
        _versions(ctx, project_id, data.asset_version_ids)
    if data.material_request_id:
        if portal:
            delivery.validate_material_request(ctx.db, ctx.actor, project_id, data.material_request_id)
        else:
            request = ctx.get(MaterialRequest, data.material_request_id)
            if request.project_id != project_id or request.state != "open":
                raise Problem(404, "material_request_not_found", "Open material request not found")
    fingerprint = hashlib.sha256(
        json.dumps(
            {"title": data.title, "body": data.body, "asset_version_ids": data.asset_version_ids},
            sort_keys=True,
            ensure_ascii=False,
        ).encode()
    ).hexdigest()
    duplicate = ctx.db.scalar(
        select(Submission)
        .where(
            Submission.project_id == project_id,
            Submission.author_id == ctx.actor.id,
            Submission.fingerprint == fingerprint,
        )
        .order_by(Submission.id)
        .limit(1)
    )
    submitted = data.model_dump()
    if portal and data.asset_version_ids:
        from fde.assets.service import submit_private_versions

        submitted["asset_version_ids"] = [
            version["id"]
            for version in submit_private_versions(ctx, project_id, data.asset_version_ids)
        ]
    row = Submission(
        project_id=project_id,
        author_id=ctx.actor.id,
        fingerprint=fingerprint,
        duplicate_of=duplicate.id if duplicate else None,
        origin="portal" if portal else "internal",
        **submitted,
    )
    ctx.db.add(row)
    changed(ctx, row, "requirement.submission_received")
    result = serialize(row, SUBMISSION_FIELDS)
    if portal:
        return delivery.publish_submission(ctx, result)
    return result


def create_clarification(ctx, submission_id, data, *, portal=False):
    from fde.delivery import service as delivery

    if portal:
        published = delivery.submission_for_reply(ctx, submission_id)
        ctx.require("portal.submit", published["project_id"])
    row = ctx.get(Submission, submission_id, lock=True)
    if not portal:
        ctx.require("project.edit", row.project_id)
        if data.audience == "customer":
            ctx.require("project.publish", row.project_id)
    # A clarification is a new immutable record; If-Match protects its thread context.
    if not portal:
        ctx.version(row)
    clarification = Clarification(
        project_id=row.project_id,
        submission_id=row.id,
        author_id=ctx.actor.id,
        body=data.body,
        audience="customer" if portal else data.audience,
    )
    ctx.db.add(clarification)
    row.revision += 1
    changed(ctx, clarification, "requirement.clarification_added")
    result = serialize(
        clarification,
        [
            "id",
            "revision",
            "project_id",
            "submission_id",
            "author_id",
            "body",
            "audience",
            "created_at",
        ],
    )
    projected_revision = None
    if clarification.audience == "customer":
        projected_revision = delivery.publish_clarification(ctx, row.id, result)
    return {**result, "submission_revision": projected_revision if portal else row.revision}


def _new_requirement(
    ctx, project_id, title, description, evidence, source_run_id=None, submission_id=None
):
    requirement = Requirement(project_id=project_id)
    ctx.db.add(requirement)
    ctx.db.flush()
    row = RequirementVersion(
        project_id=project_id,
        requirement_id=requirement.id,
        version=1,
        title=title,
        description=description,
        evidence=evidence,
        source_run_id=source_run_id,
        submission_id=submission_id,
        created_by=ctx.actor.id,
    )
    ctx.db.add(row)
    ctx.db.flush()
    requirement.current_version_id = row.id
    changed(ctx, row, "requirement.version_created")
    return serialize(row, REQUIREMENT_FIELDS)


def create_requirement(ctx, project_id, data):
    from fde.projects.service import get_project

    ctx.require("project.edit", project_id)
    get_project(ctx.db, project_id)
    if data.submission_id:
        submission = ctx.get(Submission, data.submission_id)
        if submission.project_id != project_id:
            raise Problem(422, "cross_project_reference", "Submission must belong to this project")
    return _new_requirement(
        ctx,
        project_id,
        data.title,
        data.description,
        data.evidence,
        submission_id=data.submission_id,
    )


def create_candidate_requirement(ctx, project_id, title, description, evidence, source_run_id):
    from fde.projects.service import get_project

    ctx.require("project.edit", project_id)
    get_project(ctx.db, project_id)
    if not title or len(title) > 200 or len(description) > 100000:
        raise Problem(
            422, "invalid_candidate", "Candidate requirement fields exceed supported bounds"
        )
    # Candidate provenance is data, never a confirmation or publication instruction.
    return _new_requirement(ctx, project_id, title, description, evidence, source_run_id)


def _current_locked(ctx, version_id):
    old = ctx.get(RequirementVersion, version_id)
    requirement = ctx.get(Requirement, old.requirement_id, lock=True)
    row = ctx.get(RequirementVersion, version_id, lock=True)
    if requirement.current_version_id != row.id:
        raise Problem(409, "requirement_superseded", "This requirement version has been superseded")
    return requirement, row


def new_version(ctx, version_id, data):
    from fde.delivery.service import supersede_requirement

    _, existing = _current_locked(ctx, version_id)
    ctx.require("project.edit", existing.project_id)
    ctx.version(existing)
    requirement = ctx.get(Requirement, existing.requirement_id, lock=True)
    if data.submission_id:
        submission = ctx.get(Submission, data.submission_id)
        if submission.project_id != existing.project_id:
            raise Problem(422, "cross_project_reference", "Submission must belong to this project")
    row = RequirementVersion(
        project_id=existing.project_id,
        requirement_id=existing.requirement_id,
        version=existing.version + 1,
        title=data.title,
        description=data.description,
        evidence=data.evidence,
        submission_id=data.submission_id,
        created_by=ctx.actor.id,
    )
    ctx.db.add(row)
    ctx.db.flush()
    existing.state = "superseded"
    existing.revision += 1
    requirement.current_version_id = row.id
    requirement.revision += 1
    supersede_requirement(ctx, existing.id)
    changed(ctx, existing, "requirement.version_superseded")
    changed(ctx, row, "requirement.version_created")
    return serialize(row, REQUIREMENT_FIELDS)


def requirement_details(ctx, version_id):
    from fde.delivery.service import requirement_publication

    row = ctx.get(RequirementVersion, version_id)
    ctx.require("project.read", row.project_id)
    confirmations = ctx.db.scalars(
        select(Confirmation)
        .where(Confirmation.requirement_version_id == row.id)
        .order_by(Confirmation.id)
    ).all()
    return {
        **serialize(row, REQUIREMENT_FIELDS),
        "published_at": requirement_publication(ctx.db, ctx.actor, row.project_id, row.id),
        "confirmations": [
            serialize(item, ["id", "kind", "principal_id", "requirement_version_id", "created_at"])
            for item in confirmations
        ],
    }


def transition_requirement(ctx, version_id, state):
    _, row = _current_locked(ctx, version_id)
    ctx.require("project.edit", row.project_id)
    ctx.version(row)
    allowed = {
        "draft": {"clarification", "pending_confirmation"},
        "clarification": {"pending_confirmation"},
    }
    if state not in allowed.get(row.state, set()):
        raise Problem(
            409, "invalid_requirement_transition", "Requirement state cannot make that transition"
        )
    row.state = state
    row.revision += 1
    changed(ctx, row, "requirement.state_changed")
    return serialize(row, REQUIREMENT_FIELDS)


def team_confirm(ctx, version_id):
    _, row = _current_locked(ctx, version_id)
    ctx.require("project.manage", row.project_id)
    ctx.version(row)
    if row.state != "pending_confirmation":
        raise Problem(
            409, "requirement_not_confirmable", "Requirement must be pending confirmation"
        )
    if ctx.db.scalar(
        select(Confirmation).where(
            Confirmation.requirement_version_id == row.id, Confirmation.kind == "team"
        )
    ):
        raise Problem(409, "already_team_confirmed", "Team confirmation is already recorded")
    confirmation = Confirmation(
        project_id=row.project_id,
        requirement_version_id=row.id,
        principal_id=ctx.actor.id,
        kind="team",
    )
    ctx.db.add(confirmation)
    row.revision += 1
    changed(ctx, confirmation, "requirement.team_confirmed")
    return requirement_details(ctx, row.id)


def publish_requirement(ctx, version_id):
    from fde.delivery.service import publish_requirement as publish

    _, row = _current_locked(ctx, version_id)
    ctx.require("project.publish", row.project_id)
    ctx.version(row)
    if row.state != "pending_confirmation" or not ctx.db.scalar(
        select(Confirmation).where(
            Confirmation.requirement_version_id == row.id, Confirmation.kind == "team"
        )
    ):
        raise Problem(
            409,
            "team_confirmation_required",
            "Team confirmation is required before publishing a requirement",
        )
    row.revision += 1
    changed(ctx, row, "requirement.published")
    return publish(ctx, serialize(row, REQUIREMENT_FIELDS))


def record_customer_confirmation(ctx, version_id, project_id):
    _, row = _current_locked(ctx, version_id)
    ctx.require("portal.confirm", project_id)
    if row.project_id != project_id or row.state != "pending_confirmation":
        raise Problem(
            409, "requirement_not_confirmable", "Published version is no longer confirmable"
        )
    if not ctx.db.scalar(
        select(Confirmation).where(
            Confirmation.requirement_version_id == row.id, Confirmation.kind == "team"
        )
    ):
        raise Problem(409, "team_confirmation_required", "Team confirmation has not been recorded")
    confirmation = Confirmation(
        project_id=row.project_id,
        requirement_version_id=row.id,
        principal_id=ctx.actor.id,
        kind="customer",
    )
    ctx.db.add(confirmation)
    row.state = "confirmed"
    row.revision += 1
    changed(ctx, confirmation, "requirement.customer_confirmed")


def release_requirements(db, actor, project_id, version_ids):
    access.authorize(db, actor, "project.read", project_id)
    result = []
    for version_id in dict.fromkeys(version_ids):
        row = db.get(RequirementVersion, version_id)
        if row is None or row.project_id != project_id or row.state != "confirmed":
            raise Problem(
                422,
                "unconfirmed_release_requirement",
                "Release requirements must be confirmed versions from this project",
            )
        result.append(serialize(row, ["id", "requirement_id", "version", "title"]))
    return result


def get_task(db, actor, task_id):
    row = db.get(Task, task_id)
    if row is None:
        raise Problem(404, "task_not_found", "Task not found")
    access.authorize(db, actor, "project.read", row.project_id)
    return serialize(row, TASK_FIELDS)


def find_task_by_key(db, actor, project_id, task_key):
    access.authorize(db, actor, "project.read", project_id)
    row = db.scalar(select(Task).where(Task.id == task_key, Task.project_id == project_id))
    return serialize(row, TASK_FIELDS) if row else None


def create_task_for_requirement(
    ctx, project_id, requirement_version_id, title, description, source_run_id
):
    ctx.require("project.edit", project_id)
    requirement = ctx.get(RequirementVersion, requirement_version_id)
    if requirement.project_id != project_id or requirement.state == "superseded":
        raise Problem(
            422, "invalid_task_requirement", "Task must reference a current version in this project"
        )
    if not title or len(title) > 200 or len(description) > 50000:
        raise Problem(422, "invalid_task", "Task fields exceed supported bounds")
    row = Task(
        project_id=project_id,
        requirement_version_id=requirement_version_id,
        title=title,
        description=description,
        source_run_id=source_run_id,
    )
    ctx.db.add(row)
    changed(ctx, row, "task.created_from_candidate")
    return serialize(row, TASK_FIELDS)


def get_requirement(db, actor, version_id):
    row = db.get(RequirementVersion, version_id)
    if row is None:
        raise Problem(404, "requirement_not_found", "Requirement version not found")
    access.authorize(db, actor, "project.read", row.project_id)
    return serialize(row, REQUIREMENT_FIELDS)


def create_task(ctx, project_id, data):
    from fde.identity.service import get_actor
    from fde.projects.service import get_project

    ctx.require("project.edit", project_id)
    get_project(ctx.db, project_id)
    if data.requirement_version_id:
        row = ctx.get(RequirementVersion, data.requirement_version_id)
        if row.project_id != project_id or row.state == "superseded":
            raise Problem(
                422,
                "invalid_task_requirement",
                "Tasks must reference a current version in this project",
            )
    if data.assignee_id:
        access.authorize(ctx.db, get_actor(ctx.db, data.assignee_id), "project.edit", project_id)
    _versions(ctx, project_id, data.asset_version_ids)
    row = Task(project_id=project_id, **data.model_dump())
    ctx.db.add(row)
    changed(ctx, row, "task.created")
    return serialize(row, TASK_FIELDS)


def update_task(ctx, task_id, data):
    from fde.identity.service import get_actor

    row = ctx.get(Task, task_id, lock=True)
    ctx.require("project.edit", row.project_id)
    ctx.version(row)
    updates = data.model_dump(exclude_unset=True)
    if any(
        value is None
        for key, value in updates.items()
        if key not in {"assignee_id", "blocked_reason"}
    ):
        raise Problem(422, "null_task_field", "Task text, state and attachments cannot be null")
    if "state" in updates:
        target = updates["state"]
        allowed = {
            "pending": {"in_progress"},
            "in_progress": {"blocked", "in_review"},
            "blocked": {"in_progress"},
            "in_review": {"in_progress", "completed"},
        }
        if (
            target != row.state
            and target != "cancelled"
            and target not in allowed.get(row.state, set())
        ):
            raise Problem(409, "invalid_task_transition", "Task state cannot make that transition")
        if row.state in {"completed", "cancelled"} and target != row.state:
            raise Problem(409, "task_terminal", "Completed or cancelled tasks cannot transition")
        if target == "blocked" and not updates.get("blocked_reason", row.blocked_reason):
            raise Problem(422, "block_reason_required", "A blocked task needs a reason")
    if updates.get("assignee_id"):
        access.authorize(
            ctx.db, get_actor(ctx.db, updates["assignee_id"]), "project.edit", row.project_id
        )
    if "asset_version_ids" in updates:
        _versions(ctx, row.project_id, updates["asset_version_ids"])
    for key, value in updates.items():
        setattr(row, key, value)
    if row.state == "blocked" and not row.blocked_reason:
        raise Problem(422, "block_reason_required", "A blocked task needs a reason")
    if row.state != "blocked":
        row.blocked_reason = None
    row.revision += 1
    changed(ctx, row, "task.updated")
    return serialize(row, TASK_FIELDS)


def add_commit(ctx, task_id, data):
    row = ctx.get(Task, task_id, lock=True)
    ctx.require("project.edit", row.project_id)
    ctx.version(row)
    commit = data.model_dump()
    if commit not in row.commits:
        row.commits = [*row.commits, commit]
    row.revision += 1
    changed(ctx, row, "task.commit_linked")
    return serialize(row, TASK_FIELDS)


def create_scope_change(ctx, project_id, data):
    ctx.require("project.edit", project_id)
    old = ctx.get(RequirementVersion, data.from_version_id)
    new = ctx.get(RequirementVersion, data.to_version_id)
    if (
        old.project_id != project_id
        or new.project_id != project_id
        or old.requirement_id != new.requirement_id
        or new.version <= old.version
    ):
        raise Problem(
            422,
            "invalid_scope_versions",
            "Scope change must reference ordered versions of one requirement",
        )
    row = ScopeChange(project_id=project_id, **data.model_dump())
    ctx.db.add(row)
    changed(ctx, row, "requirement.scope_change_proposed")
    return serialize(row, SCOPE_FIELDS)


def decide_scope_change(ctx, scope_id, state):
    row = ctx.get(ScopeChange, scope_id, lock=True)
    ctx.require("project.manage", row.project_id)
    ctx.version(row)
    if row.state != "proposed":
        raise Problem(409, "scope_already_decided", "Scope change has already been decided")
    if state == "approved" and ctx.get(RequirementVersion, row.to_version_id).state != "confirmed":
        raise Problem(
            409,
            "scope_confirmation_required",
            "The new requirement version must be separately confirmed by the customer",
        )
    row.state = state
    row.decided_by = ctx.actor.id
    row.revision += 1
    changed(ctx, row, "requirement.scope_change_decided")
    return serialize(row, SCOPE_FIELDS)


def create_material_request(ctx, project_id, data):
    from fde.delivery.service import publish_material_request
    from fde.projects.service import get_project

    ctx.require("project.publish", project_id)
    get_project(ctx.db, project_id)
    row = MaterialRequest(project_id=project_id, **data.model_dump())
    ctx.db.add(row)
    changed(ctx, row, "requirement.material_requested")
    return publish_material_request(
        ctx, serialize(row, ["id", "project_id", "title", "instructions"])
    )


def close_material_request(ctx, request_id, state):
    from fde.delivery.service import update_material_request

    row = ctx.get(MaterialRequest, request_id, lock=True)
    ctx.require("project.publish", row.project_id)
    ctx.version(row)
    if row.state != "open":
        raise Problem(409, "material_request_closed", "This material request is already closed")
    row.state = state
    row.revision += 1
    changed(ctx, row, "requirement.material_request_closed")
    update_material_request(ctx, row.id, row.state, row.revision)
    return serialize(row, ["id", "revision", "project_id", "title", "instructions", "state"])

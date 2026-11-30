from sqlalchemy import select

from fde.access import service as access
from fde.core.api import serialize
from fde.core.errors import Problem
from fde.identity import service as identity
from fde.projects.models import CustomerContact, CustomerOrg, Milestone, Project

PROJECT_FIELDS = [
    "id",
    "revision",
    "customer_org_id",
    "name",
    "description",
    "owner_id",
    "status",
    "created_at",
    "updated_at",
]
MILESTONE_FIELDS = ["id", "revision", "project_id", "title", "description", "status", "due_at"]


def changed(ctx, row, event, *, details=None):
    ctx.db.flush()
    project_id = row.id if isinstance(row, Project) else getattr(row, "project_id", None)
    ctx.audit(event, project_id, row.id, details=details)
    ctx.emit(event, project_id, row.id, row.revision)


def get_project(db, project_id):
    row = db.get(Project, project_id)
    if row is None:
        raise Problem(404, "project_not_found", "Project not found")
    return serialize(row, PROJECT_FIELDS)


def portal_project(db, actor, project_id):
    from fde.delivery.service import portal_project as read_projection

    return read_projection(db, actor, project_id)


def create_project(ctx, data):
    ctx.require("project.create")
    ctx.get(CustomerOrg, data.customer_org_id)
    row = Project(**data.model_dump(), owner_id=ctx.actor.id)
    ctx.db.add(row)
    ctx.db.flush()
    access.create_project_access(ctx.db, ctx.actor, row.id)
    changed(ctx, row, "project.created")
    return serialize(row, PROJECT_FIELDS)


def list_projects(ctx, after, limit):
    allowed = access.filter_projects(ctx.db, ctx.actor, "project.read")
    query = select(Project).where(Project.id.in_(allowed)).order_by(Project.id).limit(limit + 1)
    if after:
        query = query.where(Project.id > after)
    rows = ctx.db.scalars(query).all()
    return {
        "items": [serialize(row, PROJECT_FIELDS) for row in rows[:limit]],
        "next_cursor": rows[limit - 1].id if len(rows) > limit else None,
    }


def update_project(ctx, project_id, data):
    ctx.require("project.edit", project_id)
    row = ctx.get(Project, project_id, lock=True)
    ctx.version(row)
    updates = data.model_dump(exclude_unset=True)
    if any(value is None for value in updates.values()):
        raise Problem(422, "null_project_field", "Project fields cannot be null")
    for key, value in updates.items():
        setattr(row, key, value)
    row.revision += 1
    changed(ctx, row, "project.updated")
    return serialize(row, PROJECT_FIELDS)


def list_members(ctx, project_id):
    ctx.require("project.manage", project_id)
    return {
        "items": [
            {**member, "principal": identity.principal_summary(ctx.db, member["principal_id"])}
            for member in access.list_memberships(ctx.db, ctx.actor, project_id)
        ]
    }


def set_member(ctx, project_id, principal_id, data):
    ctx.require("project.manage", project_id)
    row = ctx.get(Project, project_id, lock=True)
    ctx.version(row)
    principal = identity.get_actor(ctx.db, principal_id)
    customer_role = data.role in {"customer_submitter", "customer_confirmer"}
    if customer_role != (principal.kind == "customer"):
        raise Problem(422, "membership_kind_mismatch", "Role must match the principal kind")
    if principal_id == row.owner_id and (not data.active or data.role != "owner"):
        raise Problem(409, "owner_required", "The project owner cannot be removed")
    result = access.set_membership(
        ctx.db, ctx.actor, project_id, principal_id, data.role, data.active
    )
    row.revision += 1
    changed(
        ctx,
        row,
        "project.membership_changed",
        details={"principal_id": principal_id, "role": data.role, "active": data.active},
    )
    return {**result, "project_revision": row.revision}


def create_milestone(ctx, project_id, data):
    ctx.require("project.edit", project_id)
    ctx.get(Project, project_id)
    if data.due_at is not None and data.due_at.tzinfo is None:
        raise Problem(422, "timezone_required", "Milestone dates must include a timezone")
    row = Milestone(project_id=project_id, **data.model_dump())
    ctx.db.add(row)
    changed(ctx, row, "project.milestone_created")
    return serialize(row, MILESTONE_FIELDS)


def update_milestone(ctx, milestone_id, data):
    row = ctx.get(Milestone, milestone_id, lock=True)
    ctx.require("project.edit", row.project_id)
    ctx.version(row)
    updates = data.model_dump(exclude_unset=True)
    if any(value is None for key, value in updates.items() if key != "due_at"):
        raise Problem(422, "null_milestone_field", "Milestone text and state cannot be null")
    if updates.get("due_at") is not None and updates["due_at"].tzinfo is None:
        raise Problem(422, "timezone_required", "Milestone dates must include a timezone")
    for key, value in updates.items():
        setattr(row, key, value)
    row.revision += 1
    changed(ctx, row, "project.milestone_updated")
    return serialize(row, MILESTONE_FIELDS)


def publish_progress(ctx, project_id, data):
    from fde.delivery.service import publish_project

    ctx.require("project.publish", project_id)
    row = ctx.get(Project, project_id, lock=True)
    ctx.version(row)
    milestones = ctx.db.scalars(
        select(Milestone).where(
            Milestone.project_id == project_id, Milestone.id.in_(data.milestone_ids)
        )
    ).all()
    if len(milestones) != len(set(data.milestone_ids)):
        raise Problem(
            422, "invalid_milestones", "Every published milestone must belong to this project"
        )
    row.revision += 1
    changed(ctx, row, "project.progress_published")
    return publish_project(
        ctx,
        serialize(row, PROJECT_FIELDS),
        data.summary,
        [serialize(item, MILESTONE_FIELDS) for item in milestones],
    )


def set_contact(ctx, project_id, principal_id, data):
    from fde.delivery.service import publish_contact

    ctx.require("project.manage", project_id)
    project = ctx.get(Project, project_id, lock=True)
    ctx.version(project)
    principal = identity.get_actor(ctx.db, principal_id)
    if principal.kind == "customer":
        raise Problem(422, "contact_must_be_internal", "Customer contacts must be internal members")
    access.authorize(ctx.db, principal, "project.read", project_id)
    row = ctx.db.scalar(
        select(CustomerContact)
        .where(
            CustomerContact.project_id == project_id, CustomerContact.principal_id == principal_id
        )
        .with_for_update()
    )
    if row is None:
        row = CustomerContact(project_id=project_id, principal_id=principal_id, active=data.active)
        ctx.db.add(row)
    else:
        row.active = data.active
        row.revision += 1
    project.revision += 1
    access.bump_revision(ctx.db, project_id)
    changed(ctx, row, "project.customer_contact_changed")
    result = publish_contact(
        ctx,
        project_id,
        row.id,
        principal_id,
        identity.principal_summary(ctx.db, principal_id)["display_name"],
        data.active,
    )
    return {**result, "project_revision": project.revision}

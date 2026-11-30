import hashlib
import json

from sqlalchemy import select

from fde.access import service as access
from fde.core.api import serialize
from fde.core.db import utcnow
from fde.core.errors import Problem
from fde.delivery.models import (
    Acceptance,
    PortalContact,
    PortalMaterialRequest,
    PortalProject,
    PortalRelease,
    PortalRequirement,
    PortalSubmission,
    ReleaseManifest,
)

RELEASE_FIELDS = [
    "id",
    "revision",
    "project_id",
    "title",
    "notes",
    "state",
    "manifest",
    "manifest_sha256",
    "audience_principal_ids",
    "frozen_at",
    "published_at",
]
PORTAL_RELEASE_FIELDS = [
    "id",
    "revision",
    "project_id",
    "title",
    "notes",
    "state",
    "manifest",
    "manifest_sha256",
    "published_at",
]
PORTAL_PROJECT_FIELDS = [
    "id",
    "revision",
    "name",
    "status",
    "summary",
    "milestones",
    "published_at",
]
ACCEPTANCE_FIELDS = [
    "id", "revision", "release_id", "manifest_sha256", "principal_id", "decision",
    "comment", "created_at",
]
PORTAL_REQUIREMENT_FIELDS = [
    "id",
    "revision",
    "project_id",
    "requirement_id",
    "version",
    "title",
    "description",
    "state",
    "published_at",
    "confirmed_by",
    "confirmed_at",
]
PORTAL_SUBMISSION_FIELDS = [
    "id",
    "revision",
    "project_id",
    "author_id",
    "title",
    "body",
    "asset_version_ids",
    "clarifications",
    "duplicate_of",
    "material_request_id",
    "state",
    "created_at",
]


def changed(ctx, row, event, *, customer=False):
    ctx.db.flush()
    project_id = row.id if isinstance(row, PortalProject) else row.project_id
    ctx.audit(event, project_id, row.id)
    ctx.emit(
        event, project_id, row.id, row.revision, audience="customer" if customer else "internal"
    )


def _projection(db, model, object_id, *, lock=False):
    query = select(model).where(model.id == object_id)
    if lock:
        query = query.with_for_update()
    row = db.scalar(query)
    if row is None:
        raise Problem(404, "published_object_not_found", "Published object not found")
    return row


def portal_project(db, actor, project_id):
    access.authorize(db, actor, "portal.read", project_id)
    return {**serialize(_projection(db, PortalProject, project_id), PORTAL_PROJECT_FIELDS),
            "my_role": access.current_role(db, actor, project_id)}


def portal_projects(ctx, after, limit):
    ids = access.filter_projects(ctx.db, ctx.actor, "portal.read")
    query = (
        select(PortalProject)
        .where(PortalProject.id.in_(ids))
        .order_by(PortalProject.id)
        .limit(limit + 1)
    )
    if after:
        query = query.where(PortalProject.id > after)
    rows = ctx.db.scalars(query).all()
    return _page(rows, limit, PORTAL_PROJECT_FIELDS)


def _page(rows, limit, fields):
    return {
        "items": [serialize(row, fields) for row in rows[:limit]],
        "next_cursor": rows[limit - 1].id if len(rows) > limit else None,
    }


def publish_project(ctx, project, summary, milestones):
    row = ctx.db.get(PortalProject, project["id"])
    values = {
        "name": project["name"],
        "status": project["status"],
        "summary": summary,
        "milestones": milestones,
        "published_at": utcnow(),
        "revision": project["revision"],
    }
    if row is None:
        row = PortalProject(id=project["id"], **values)
        ctx.db.add(row)
    else:
        for key, value in values.items():
            setattr(row, key, value)
    changed(ctx, row, "portal.progress_published", customer=True)
    return serialize(row, PORTAL_PROJECT_FIELDS)


def publish_contact(ctx, project_id, contact_id, principal_id, display_name, active):
    row = ctx.db.get(PortalContact, contact_id)
    if row is None:
        row = PortalContact(
            id=contact_id,
            project_id=project_id,
            principal_id=principal_id,
            display_name=display_name,
            active=active,
        )
        ctx.db.add(row)
    else:
        row.display_name = display_name
        row.active = active
        row.revision += 1
    ctx.db.flush()
    return serialize(row, ["id", "revision", "display_name", "active"])


def portal_contacts(ctx, project_id, after, limit):
    portal_project(ctx.db, ctx.actor, project_id)
    query = (
        select(PortalContact)
        .where(PortalContact.project_id == project_id, PortalContact.active.is_(True))
        .order_by(PortalContact.id)
    )
    if after:
        query = query.where(PortalContact.id > after)
    # Recheck membership to hide contacts revoked after publication.
    from fde.identity.service import get_actor

    rows = []
    for row in ctx.db.scalars(query):
        try:
            access.authorize(
                ctx.db, get_actor(ctx.db, row.principal_id), "project.read", project_id
            )
        except Problem:
            continue
        rows.append(row)
        if len(rows) > limit:
            break
    return _page(rows, limit, ["id", "revision", "display_name"])


def allowed_contact(db, actor, project_id, contact_id):
    from fde.identity.service import get_actor

    portal_project(db, actor, project_id)
    row = _projection(db, PortalContact, contact_id)
    if row.project_id != project_id or not row.active:
        raise Problem(404, "contact_not_found", "Allowed contact not found")
    access.authorize(db, get_actor(db, row.principal_id), "project.read", project_id)
    return {"id": row.id, "principal_id": row.principal_id, "display_name": row.display_name}


def publish_submission(ctx, submission):
    fields = [
        "id",
        "project_id",
        "author_id",
        "title",
        "body",
        "asset_version_ids",
        "duplicate_of",
        "material_request_id",
    ]
    row = PortalSubmission(**{key: submission[key] for key in fields})
    ctx.db.add(row)
    ctx.db.flush()
    return serialize(row, PORTAL_SUBMISSION_FIELDS)


def portal_submissions(ctx, project_id, after, limit):
    portal_project(ctx.db, ctx.actor, project_id)
    query = (
        select(PortalSubmission)
        .where(
            PortalSubmission.project_id == project_id, PortalSubmission.author_id == ctx.actor.id
        )
        .order_by(PortalSubmission.id)
        .limit(limit + 1)
    )
    if after:
        query = query.where(PortalSubmission.id > after)
    return _page(ctx.db.scalars(query).all(), limit, PORTAL_SUBMISSION_FIELDS)


def portal_submission(db, actor, submission_id, *, lock=False):
    row = _projection(db, PortalSubmission, submission_id, lock=lock)
    access.authorize(db, actor, "portal.read", row.project_id)
    if row.author_id != actor.id:
        raise Problem(404, "submission_not_found", "Submission not found")
    return serialize(row, PORTAL_SUBMISSION_FIELDS)


def submission_for_reply(ctx, submission_id):
    row = _projection(ctx.db, PortalSubmission, submission_id, lock=True)
    ctx.require("portal.submit", row.project_id)
    if row.author_id != ctx.actor.id:
        raise Problem(404, "submission_not_found", "Submission not found")
    ctx.version(row)
    return serialize(row, PORTAL_SUBMISSION_FIELDS)


def publish_clarification(ctx, submission_id, clarification):
    row = ctx.db.get(PortalSubmission, submission_id)
    if row is not None:
        row.clarifications = [*row.clarifications, clarification]
        row.revision += 1
        return row.revision
    return None


def publish_requirement(ctx, version):
    row = ctx.db.get(PortalRequirement, version["id"])
    if row is not None:
        raise Problem(
            409, "requirement_already_published", "This requirement version was already published"
        )
    row = PortalRequirement(
        id=version["id"],
        project_id=version["project_id"],
        requirement_id=version["requirement_id"],
        version=version["version"],
        title=version["title"],
        description=version["description"],
        revision=version["revision"],
        published_at=utcnow(),
    )
    ctx.db.add(row)
    changed(ctx, row, "portal.requirement_published", customer=True)
    return serialize(row, PORTAL_REQUIREMENT_FIELDS)


def supersede_requirement(ctx, version_id):
    row = ctx.db.get(PortalRequirement, version_id)
    if row:
        row.state = "superseded"
        row.revision += 1


def requirement_publication(db, actor, project_id, version_id):
    """Internal detail receives publication metadata through this domain value API."""
    access.authorize(db, actor, "project.read", project_id)
    return db.scalar(select(PortalRequirement.published_at).where(
        PortalRequirement.id == version_id, PortalRequirement.project_id == project_id,
    ))


def portal_requirements(ctx, project_id, after, limit):
    portal_project(ctx.db, ctx.actor, project_id)
    query = (
        select(PortalRequirement)
        .where(PortalRequirement.project_id == project_id)
        .order_by(PortalRequirement.id)
        .limit(limit + 1)
    )
    if after:
        query = query.where(PortalRequirement.id > after)
    return _page(ctx.db.scalars(query).all(), limit, PORTAL_REQUIREMENT_FIELDS)


def portal_requirement(db, actor, version_id):
    row = _projection(db, PortalRequirement, version_id)
    access.authorize(db, actor, "portal.read", row.project_id)
    return serialize(row, PORTAL_REQUIREMENT_FIELDS)


def confirm_requirement(ctx, version_id):
    from fde.requirements.service import record_customer_confirmation

    row = _projection(ctx.db, PortalRequirement, version_id)
    ctx.require("portal.confirm", row.project_id)
    ctx.version(row)
    if row.state != "pending_confirmation":
        raise Problem(
            409,
            "requirement_not_confirmable",
            "Only the current published requirement version can be confirmed",
        )
    record_customer_confirmation(ctx, row.id, row.project_id)
    row = _projection(ctx.db, PortalRequirement, version_id, lock=True)
    ctx.version(row)
    row.state = "confirmed"
    row.confirmed_by = ctx.actor.id
    row.confirmed_at = utcnow()
    row.revision += 1
    changed(ctx, row, "portal.requirement_confirmed", customer=True)
    return serialize(row, PORTAL_REQUIREMENT_FIELDS)


def publish_material_request(ctx, request):
    row = PortalMaterialRequest(
        id=request["id"],
        project_id=request["project_id"],
        title=request["title"],
        instructions=request["instructions"],
    )
    ctx.db.add(row)
    changed(ctx, row, "portal.material_requested", customer=True)
    return serialize(row, ["id", "revision", "project_id", "title", "instructions", "state"])


def portal_material_requests(ctx, project_id, after, limit):
    portal_project(ctx.db, ctx.actor, project_id)
    query = (
        select(PortalMaterialRequest)
        .where(PortalMaterialRequest.project_id == project_id)
        .order_by(PortalMaterialRequest.id)
        .limit(limit + 1)
    )
    if after:
        query = query.where(PortalMaterialRequest.id > after)
    return _page(
        ctx.db.scalars(query).all(),
        limit,
        ["id", "revision", "project_id", "title", "instructions", "state"],
    )


def validate_material_request(db, actor, project_id, request_id):
    row = _projection(db, PortalMaterialRequest, request_id)
    access.authorize(db, actor, "portal.submit", project_id)
    if row.project_id != project_id or row.state != "open":
        raise Problem(404, "material_request_not_found", "Open material request not found")


def update_material_request(ctx, request_id, state, revision):
    row = _projection(ctx.db, PortalMaterialRequest, request_id, lock=True)
    row.state, row.revision = state, revision
    changed(ctx, row, "portal.material_request_updated", customer=True)


def _manifest(data):
    return {
        "asset_version_ids": data.asset_version_ids,
        "commits": [commit.model_dump() for commit in data.commits],
        "requirement_version_ids": data.requirement_version_ids,
    }


def create_release(ctx, project_id, data):
    from fde.projects.service import get_project

    ctx.require("project.edit", project_id)
    get_project(ctx.db, project_id)
    row = ReleaseManifest(
        project_id=project_id,
        title=data.title,
        notes=data.notes,
        manifest=_manifest(data),
        audience_principal_ids=data.audience_principal_ids,
    )
    ctx.db.add(row)
    changed(ctx, row, "release.created")
    return serialize(row, RELEASE_FIELDS)


def update_release(ctx, release_id, data):
    row = ctx.get(ReleaseManifest, release_id, lock=True)
    ctx.require("project.edit", row.project_id)
    ctx.version(row)
    if row.state != "draft":
        raise Problem(
            409, "release_immutable", "Frozen release contents cannot change; create a new release"
        )
    row.title, row.notes = data.title, data.notes
    row.manifest = _manifest(data)
    row.audience_principal_ids = data.audience_principal_ids
    row.revision += 1
    changed(ctx, row, "release.updated")
    return serialize(row, RELEASE_FIELDS)


def freeze_release(ctx, release_id):
    from fde.assets.service import validate_release_versions
    from fde.requirements.service import release_requirements

    row = ctx.get(ReleaseManifest, release_id, lock=True)
    ctx.require("project.publish", row.project_id)
    ctx.version(row)
    if row.state != "draft":
        raise Problem(409, "invalid_release_transition", "Only draft releases can be frozen")
    versions = validate_release_versions(
        ctx.db, ctx.actor, row.project_id, row.manifest["asset_version_ids"]
    )
    requirements = release_requirements(
        ctx.db, ctx.actor, row.project_id, row.manifest["requirement_version_ids"]
    )
    members = access.list_memberships(ctx.db, ctx.actor, row.project_id)
    eligible = {
        member["principal_id"]
        for member in members
        if member["active"] and member["role"] in {"customer_submitter", "customer_confirmer"}
    }
    if set(row.audience_principal_ids) - eligible:
        raise Problem(
            422,
            "invalid_release_audience",
            "Release audience must consist of current project customers",
        )
    if not versions and not row.manifest["commits"]:
        raise Problem(
            422, "empty_release", "A release needs at least one fixed file version or Git commit"
        )
    # Freeze value objects, never pointers to the current file or branch.
    row.manifest = {
        "files": [
            {key: version[key] for key in ["id", "asset_id", "sha256", "size", "filename"]}
            for version in versions
        ],
        "commits": row.manifest["commits"],
        "requirements": requirements,
    }
    envelope = {
        "manifest": row.manifest,
        "title": row.title,
        "notes": row.notes,
        "audience_principal_ids": row.audience_principal_ids,
    }
    row.manifest_sha256 = hashlib.sha256(
        json.dumps(envelope, sort_keys=True, separators=(",", ":"), ensure_ascii=False).encode()
    ).hexdigest()
    row.state = "frozen"
    row.frozen_at = utcnow()
    row.revision += 1
    changed(ctx, row, "release.frozen")
    return serialize(row, RELEASE_FIELDS)


def publish_release(ctx, release_id):
    from fde.assets.service import validate_release_versions

    row = ctx.get(ReleaseManifest, release_id, lock=True)
    ctx.require("project.publish", row.project_id)
    ctx.version(row)
    if row.state != "frozen":
        raise Problem(409, "invalid_release_transition", "Only frozen releases can be published")
    # Recheck access and asset quarantine/revocation at publication time.
    validate_release_versions(
        ctx.db, ctx.actor, row.project_id, [file["id"] for file in row.manifest["files"]]
    )
    row.state = "published"
    row.published_at = utcnow()
    row.revision += 1
    projection = PortalRelease(
        id=row.id,
        revision=row.revision,
        project_id=row.project_id,
        title=row.title,
        notes=row.notes,
        state=row.state,
        manifest=row.manifest,
        manifest_sha256=row.manifest_sha256,
        audience_principal_ids=row.audience_principal_ids,
        published_at=row.published_at,
    )
    ctx.db.add(projection)
    changed(ctx, row, "release.published")
    ctx.emit(
        "portal.release_published",
        row.project_id,
        row.id,
        row.revision,
        audience="private" if row.audience_principal_ids else "customer",
        participants=row.audience_principal_ids or None,
    )
    return serialize(row, RELEASE_FIELDS)


def _release_visible(db, actor, row):
    access.authorize(db, actor, "portal.read", row.project_id)
    if row.audience_principal_ids and actor.id not in row.audience_principal_ids:
        raise Problem(404, "release_not_found", "Published release not found")


def portal_release(db, actor, release_id):
    row = _projection(db, PortalRelease, release_id)
    _release_visible(db, actor, row)
    return serialize(row, PORTAL_RELEASE_FIELDS)


def get_release(db, actor, release_id):
    row = db.get(ReleaseManifest, release_id)
    if row is None:
        raise Problem(404, "release_not_found", "Release not found")
    access.authorize(db, actor, "project.read", row.project_id)
    return serialize(row, RELEASE_FIELDS)


def get_release_detail(db, actor, release_id):
    release = get_release(db, actor, release_id)
    acceptance = db.scalar(select(Acceptance).where(
        Acceptance.release_id == release_id, Acceptance.project_id == release["project_id"],
        Acceptance.manifest_sha256 == release["manifest_sha256"],
    ))
    return {**release, "acceptance": serialize(acceptance, ACCEPTANCE_FIELDS) if acceptance else None}


def portal_release_detail(db, actor, release_id):
    row = _projection(db, PortalRelease, release_id)
    _release_visible(db, actor, row)
    # The portal never joins internal acceptance records, including for older releases.
    return {**serialize(row, PORTAL_RELEASE_FIELDS), "acceptance": row.acceptance_snapshot}


def portal_releases(ctx, project_id, after, limit):
    portal_project(ctx.db, ctx.actor, project_id)
    query = (
        select(PortalRelease)
        .where(PortalRelease.project_id == project_id)
        .order_by(PortalRelease.id)
    )
    if after:
        query = query.where(PortalRelease.id > after)
    rows = []
    for row in ctx.db.scalars(query):
        if row.audience_principal_ids and ctx.actor.id not in row.audience_principal_ids:
            continue
        rows.append(row)
        if len(rows) > limit:
            break
    return _page(rows, limit, PORTAL_RELEASE_FIELDS)


def portal_version_allowed(db, actor, version_id):
    ids = access.filter_projects(db, actor, "portal.read")
    # JSON containment is a projection-only lookup and never falls back to assets.
    rows = db.scalars(
        select(PortalRelease).where(
            PortalRelease.project_id.in_(ids),
            PortalRelease.manifest.contains({"files": [{"id": version_id}]}),
        )
    )
    return any(
        not row.audience_principal_ids or actor.id in row.audience_principal_ids for row in rows
    )


def portal_file_version(db, actor, version_id):
    ids = access.filter_projects(db, actor, "portal.read")
    rows = db.scalars(
        select(PortalRelease).where(
            PortalRelease.project_id.in_(ids),
            PortalRelease.manifest.contains({"files": [{"id": version_id}]}),
        )
    )
    for row in rows:
        if row.audience_principal_ids and actor.id not in row.audience_principal_ids:
            continue
        for file in row.manifest["files"]:
            if file["id"] == version_id:
                return {**file, "project_id": row.project_id}
    raise Problem(
        404, "version_not_published", "Fixed file version is not in an accessible release"
    )


def accept_release(ctx, release_id, data):
    projection = _projection(ctx.db, PortalRelease, release_id, lock=True)
    _release_visible(ctx.db, ctx.actor, projection)
    ctx.require("portal.confirm", projection.project_id)
    ctx.version(projection)
    if projection.state != "published":
        raise Problem(
            409, "release_already_decided", "This fixed release already has an acceptance decision"
        )
    if data.manifest_sha256 != projection.manifest_sha256:
        raise Problem(
            409, "manifest_mismatch", "Acceptance must bind to the exact published manifest"
        )
    row = ctx.get(ReleaseManifest, projection.id, lock=True)
    if row.manifest_sha256 != projection.manifest_sha256 or row.state != "published":
        raise Problem(
            409,
            "release_state_conflict",
            "The published release is no longer available for acceptance",
        )
    acceptance = Acceptance(
        project_id=row.project_id,
        release_id=row.id,
        manifest_sha256=row.manifest_sha256,
        principal_id=ctx.actor.id,
        decision=data.decision,
        comment=data.comment,
    )
    ctx.db.add(acceptance)
    row.state = projection.state = "accepted" if data.decision == "accept" else "rejected"
    row.revision += 1
    projection.revision += 1
    ctx.db.flush()
    projection.acceptance_snapshot = serialize(acceptance, ACCEPTANCE_FIELDS)
    changed(ctx, acceptance, "release.acceptance_recorded")
    ctx.emit(
        "portal.release_decided",
        row.project_id,
        row.id,
        row.revision,
        audience="private" if row.audience_principal_ids else "customer",
        participants=row.audience_principal_ids or None,
    )
    return {
        "release": serialize(projection, PORTAL_RELEASE_FIELDS),
        "acceptance": serialize(acceptance, ACCEPTANCE_FIELDS),
    }

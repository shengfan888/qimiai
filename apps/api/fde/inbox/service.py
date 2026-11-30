from sqlalchemy import case, exists, literal, or_, select, union

from fde.access.service import authorize
from fde.core.db import utcnow
from fde.core.errors import Problem
from fde.inbox.models import InboxItem, ProjectCandidate


def get_item(db, actor, item_id, *, lock=False):
    stmt = select(InboxItem).where(InboxItem.id == item_id)
    row = db.scalar((stmt.with_for_update() if lock else stmt)
                    .execution_options(populate_existing=lock))
    if row is None:
        raise Problem(404, "inbox_item_not_found", "Inbox item not found.")
    authorize(db, actor, "private.read", audience="private", owner_id=row.owner_id)
    return row


def item_dict(row, candidates=()):
    return {**{key: getattr(row, key) for key in (
        "id", "revision", "owner_id", "title", "source_kind", "source_reference", "source_time",
        "completeness", "asset_version_id", "capture_session_id", "state", "created_at"
    )}, "audience": "private", "metadata": row.metadata_json,
        "continuous_capture": row.source_kind == "capture",
        "project_ids": sorted({candidate.project_id for candidate in candidates
                               if candidate.confirmed and candidate.classification in {"relevant", "cross_project"}})}


def candidate_dict(row):
    return {key: getattr(row, key) for key in (
        "id", "revision", "project_id", "classification", "reason", "confirmed", "suggested_by"
    )}


def candidates(db, item_id):
    return list(db.scalars(select(ProjectCandidate).where(
        ProjectCandidate.item_id == item_id).order_by(ProjectCandidate.id)))


def detail(db, row):
    rows = candidates(db, row.id)
    return {**item_dict(row, rows), "candidates": [candidate_dict(candidate) for candidate in rows]}


def list_items(db, actor, *, limit=50, after=None, order="oldest"):
    stmt = select(InboxItem).where(InboxItem.owner_id == actor.id)
    if after:
        stmt = stmt.where(InboxItem.id < after if order == "recent" else InboxItem.id > after)
    rows = list(db.scalars(stmt.order_by(
        InboxItem.id.desc() if order == "recent" else InboxItem.id).limit(limit + 1)))
    grouped = {row.id: [] for row in rows[:limit]}
    if grouped:
        for candidate in db.scalars(select(ProjectCandidate).where(ProjectCandidate.item_id.in_(grouped))):
            grouped[candidate.item_id].append(candidate)
    return {"items": [item_dict(row, grouped[row.id]) for row in rows[:limit]],
            "next_cursor": rows[limit - 1].id if len(rows) > limit else None}


def material_query(actor, *, project_id=None, kind=None, query=None, unassigned=False):
    """Composable private projection; the material layer does not own inbox storage."""
    from fde.assets.service import material_version_kind

    material_kind = case(
        (InboxItem.capture_session_id.is_not(None), literal("capture")),
        (InboxItem.asset_version_id.is_not(None), material_version_kind(InboxItem.asset_version_id)),
        (InboxItem.metadata_json["material_kind"].astext == "link", literal("link")),
        else_=literal("note"))
    statement = select(InboxItem.id.label("source_id"), literal("inbox").label("source"),
                       InboxItem.created_at.label("created_at")).where(InboxItem.owner_id == actor.id)
    assigned = select(ProjectCandidate.id).where(ProjectCandidate.item_id == InboxItem.id,
        ProjectCandidate.confirmed.is_(True), ProjectCandidate.classification.in_(["relevant", "cross_project"]))
    if project_id:
        statement = statement.where(exists(assigned.where(ProjectCandidate.project_id == project_id)))
    if unassigned:
        statement = statement.where(~exists(assigned))
    if kind:
        statement = statement.where(material_kind == kind)
    if query:
        statement = statement.where(InboxItem.title.icontains(query, autoescape=True))
    return statement


def material_version_query(actor):
    from fde.capture.service import material_version_query as capture_versions

    return union(select(InboxItem.asset_version_id).where(InboxItem.owner_id == actor.id,
        InboxItem.asset_version_id.is_not(None)), capture_versions(actor))


def _locked_item(ctx, item_id, expected_revision=None):
    item = get_item(ctx.db, ctx.actor, item_id)
    if item.capture_session_id:
        # Stop, attribution, and late segment confirmation share the same lock order.
        from fde.capture.service import session
        session(ctx.db, ctx.actor, item.capture_session_id, lock=True)
    item = get_item(ctx.db, ctx.actor, item_id, lock=True)
    ctx.require("private.edit", audience="private", owner_id=item.owner_id)
    if expected_revision is None:
        ctx.version(item)
    elif item.revision != expected_revision:
        raise Problem(409, "revision_conflict", "资料已变化，请刷新后重试", current_revision=item.revision)
    return item


def _insert(ctx, **values):
    row = InboxItem(owner_id=ctx.actor.id, state="unassigned", **values)
    ctx.db.add(row)
    ctx.db.flush()
    ctx.emit("inbox.created", None, row.id, row.revision, audience="private", owner_id=row.owner_id)
    return row


def create(ctx, data):
    ctx.require("private.edit", audience="private", owner_id=ctx.actor.id)
    capture = None
    if data.source_kind == "capture":
        from fde.capture.service import session
        if not data.capture_session_id:
            raise Problem(422, "capture_session_required", "A capture source must reference a recorded session.")
        capture = session(ctx.db, ctx.actor, data.capture_session_id, lock=True)
    elif data.capture_session_id:
        raise Problem(422, "manual_capture_claim", "Manual imports cannot claim a continuous capture session.")
    if data.asset_version_id:
        from fde.assets.service import lock_version_access
        version = lock_version_access(ctx.db, ctx.actor, data.asset_version_id)
        if version["audience"] != "private" or version["owner_id"] != ctx.actor.id:
            raise Problem(409, "inbox_private_source", "A personal inbox source must belong to its owner and remain private.")
    if capture:
        existing = ensure_capture_item(ctx, capture, data=data)
        return item_dict(existing, candidates(ctx.db, existing.id))
    if data.asset_version_id:
        existing = ctx.db.scalar(select(InboxItem).where(
            InboxItem.owner_id == ctx.actor.id,
            InboxItem.asset_version_id == data.asset_version_id).order_by(InboxItem.id).limit(1))
        if existing:
            return item_dict(existing, candidates(ctx.db, existing.id))
    row = _insert(ctx, title=data.title, source_kind=data.source_kind,
                  source_reference=data.source_reference, source_time=data.source_time,
                  completeness=data.completeness, asset_version_id=data.asset_version_id,
                  capture_session_id=None, metadata_json=data.metadata)
    return item_dict(row)


def ensure_capture_item(ctx, capture, *, data=None):
    """Caller holds the capture session lock, including for a repeated stop/import."""
    from fde.capture.service import inbox_capture_details

    row = ctx.db.scalar(select(InboxItem).where(
        InboxItem.owner_id == capture.owner_id, InboxItem.capture_session_id == capture.id)
        .order_by(InboxItem.id).limit(1).with_for_update())
    summary = inbox_capture_details(ctx.db, capture)
    if row:
        _capture_completeness(ctx, row, summary["completeness"])
        return row
    return _insert(ctx, title=data.title if data else capture.label, source_kind="capture",
                   source_reference=data.source_reference if data else None,
                   source_time=data.source_time if data else capture.utc_origin,
                   completeness=summary["completeness"],
                   asset_version_id=data.asset_version_id if data else None,
                   capture_session_id=capture.id,
                   metadata_json=data.metadata if data else {"capture_mode": summary["capture_mode"]})


def _capture_completeness(ctx, item, completeness):
    if completeness != item.completeness:
        item.completeness = completeness
        item.revision += 1
        ctx.emit("inbox.updated", None, item.id, item.revision, audience="private", owner_id=item.owner_id)


def refresh_capture_item(ctx, capture):
    from fde.capture.service import inbox_capture_details

    item = ctx.db.scalar(select(InboxItem).where(
        InboxItem.owner_id == capture.owner_id, InboxItem.capture_session_id == capture.id)
        .order_by(InboxItem.id).limit(1).with_for_update())
    if item:
        _capture_completeness(ctx, item, inbox_capture_details(ctx.db, capture)["completeness"])


def edit(ctx, item_id, data):
    item = get_item(ctx.db, ctx.actor, item_id, lock=True)
    ctx.require("private.edit", audience="private", owner_id=item.owner_id)
    ctx.version(item)
    changes = data.model_dump(exclude_unset=True)
    metadata = dict(item.metadata_json)
    changed = [key for key, value in changes.items()
               if value != (metadata.get("note", "") if key == "note" else getattr(item, key))]
    if not changed:
        return detail(ctx.db, item)
    history = metadata.get("edit_history", [])
    history = history if isinstance(history, list) else []
    # Keep a bounded private revision trail; uploaded originals are never rewritten.
    metadata["edit_history"] = [*history[-19:], {
        "revision": item.revision, "title": item.title, "note": metadata.get("note", ""),
        "source_reference": item.source_reference, "edited_at": utcnow().isoformat(),
    }]
    for key in changed:
        if key == "note":
            metadata["note"] = changes[key]
        else:
            setattr(item, key, changes[key])
    item.metadata_json = metadata
    previous_revision = item.revision
    item.revision += 1
    ctx.audit("inbox.edited", None, item.id,
              {"fields": changed, "previous_revision": previous_revision, "revision": item.revision})
    ctx.emit("inbox.updated", None, item.id, item.revision, audience="private", owner_id=item.owner_id)
    ctx.db.flush()
    return detail(ctx.db, item)


def _source_assets(ctx, item):
    from fde.assets.service import get_version

    versions = {item.asset_version_id} if item.asset_version_id else set()
    if item.capture_session_id:
        from fde.capture.service import confirmed_version_ids
        versions.update(confirmed_version_ids(ctx.db, ctx.actor, item.capture_session_id))
    return sorted({get_version(ctx.db, ctx.actor, version_id)["asset_id"] for version_id in versions})


def _still_referenced(ctx, item, asset_id, project_id):
    from fde.assets.service import private_asset_version_ids
    from fde.capture.service import sessions_for_versions

    versions = private_asset_version_ids(ctx.db, ctx.actor, asset_id)
    captures = sessions_for_versions(ctx.db, ctx.actor, versions)
    return ctx.db.scalar(select(InboxItem.id).join(ProjectCandidate,
        ProjectCandidate.item_id == InboxItem.id).where(
            InboxItem.id != item.id, InboxItem.owner_id == item.owner_id,
            ProjectCandidate.project_id == project_id, ProjectCandidate.confirmed.is_(True),
            ProjectCandidate.classification.in_({"relevant", "cross_project"}),
            or_(InboxItem.asset_version_id.in_(versions), InboxItem.capture_session_id.in_(captures)))
        .limit(1)) is not None


def _sync_associations(ctx, item, old_projects, new_projects):
    from fde.assets.service import assign_private_asset, unassign_private_asset

    for asset_id in _source_assets(ctx, item):
        for project_id in sorted(new_projects):
            assign_private_asset(ctx, asset_id, project_id)
        for project_id in sorted(old_projects - new_projects):
            if not _still_referenced(ctx, item, asset_id, project_id):
                unassign_private_asset(ctx, asset_id, project_id)


def assign(ctx, item_id, project_id, *, expected_revision=None):
    item = _locked_item(ctx, item_id, expected_revision)
    rows = candidates(ctx.db, item.id)
    confirmed = [row for row in rows if row.confirmed and row.classification in {"relevant", "cross_project"}]
    old_projects = {row.project_id for row in confirmed}
    new_projects = {project_id} if project_id else set()
    if project_id:
        ctx.require("project.read", project_id)
    if (len(old_projects) > 1 or any(row.classification == "cross_project" for row in rows)) and old_projects != new_projects:
        raise Problem(409, "inbox_cross_project_assignment", "This item has cross-project attribution; review its candidates before replacing it.")
    if old_projects == new_projects:
        return detail(ctx.db, item)
    _sync_associations(ctx, item, old_projects, new_projects)
    for row in confirmed:
        if row.project_id != project_id:
            row.confirmed = False
            row.revision += 1
    if project_id:
        target = next((row for row in rows if row.project_id == project_id), None)
        if target is None:
            target = ProjectCandidate(item_id=item.id, project_id=project_id,
                                      classification="relevant", reason="", confirmed=True, suggested_by="human")
            ctx.db.add(target)
        else:
            target.classification, target.confirmed, target.suggested_by = "relevant", True, "human"
            target.revision += 1
    item.state = "reviewed" if project_id else "unassigned"
    item.revision += 1
    ctx.audit("inbox.assigned", None, item.id,
              {"previous_project_ids": sorted(old_projects), "project_ids": sorted(new_projects), "audience": "private"})
    ctx.emit("inbox.attribution_confirmed", None, item.id, item.revision,
             audience="private", owner_id=item.owner_id, payload={"project_ids": sorted(new_projects)})
    ctx.db.flush()
    return detail(ctx.db, item)


def set_candidate(ctx, item_id, data):
    item = _locked_item(ctx, item_id)
    ctx.require("project.read", data.project_id)
    row = ctx.db.scalar(select(ProjectCandidate).where(ProjectCandidate.item_id == item.id, ProjectCandidate.project_id == data.project_id))
    if row is None:
        row = ProjectCandidate(item_id=item.id, project_id=data.project_id, classification=data.classification,
                               reason=data.reason, suggested_by="human", confirmed=False)
        ctx.db.add(row)
    else:
        if row.confirmed and row.classification in {"relevant", "cross_project"}:
            _sync_associations(ctx, item, {row.project_id}, set())
        row.classification, row.reason, row.confirmed = data.classification, data.reason, False
        row.revision += 1
    item.revision += 1
    ctx.db.flush()
    return {**candidate_dict(row), "item_revision": item.revision, "audience": "private"}


def confirm_candidate(ctx, item_id, candidate_id):
    item = _locked_item(ctx, item_id)
    row = ctx.db.get(ProjectCandidate, candidate_id)
    if row is None or row.item_id != item.id:
        raise Problem(404, "candidate_not_found", "Project candidate not found.")
    ctx.require("project.read", row.project_id)
    if row.classification not in {"relevant", "cross_project", "excluded"}:
        raise Problem(409, "candidate_uncertain", "Resolve uncertain classification before confirming attribution.")
    _sync_associations(ctx, item, {row.project_id},
                       {row.project_id} if row.classification != "excluded" else set())
    row.confirmed = True
    row.revision += 1
    item.state = "reviewed"
    item.revision += 1
    ctx.emit("inbox.attribution_confirmed", None, item.id, item.revision,
             audience="private", owner_id=item.owner_id, payload={"candidate_id": row.id})
    ctx.audit("inbox.attribution_confirmed", row.project_id, item.id,
              {"candidate_id": row.id, "audience": "private"})
    return {**candidate_dict(row), "item_revision": item.revision, "audience": "private"}


def capture_segment_confirmed(ctx, capture, version_id):
    """Attach late segments to the session's existing attribution, never a new inbox row."""
    from fde.assets.service import assign_private_asset, get_version
    from fde.capture.service import inbox_capture_details

    item = ctx.db.scalar(select(InboxItem).where(
        InboxItem.owner_id == capture.owner_id, InboxItem.capture_session_id == capture.id)
        .order_by(InboxItem.id).limit(1).with_for_update())
    if item is None:
        return
    version = get_version(ctx.db, ctx.actor, version_id)
    for project_id in item_dict(item, candidates(ctx.db, item.id))["project_ids"]:
        assign_private_asset(ctx, version["asset_id"], project_id)
    _capture_completeness(ctx, item, inbox_capture_details(ctx.db, capture)["completeness"])

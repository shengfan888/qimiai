from uuid import UUID

from sqlalchemy import select, tuple_, union_all

from fde.access.service import filter_projects
from fde.assets import service as assets
from fde.core.errors import Problem
from fde.inbox import service as inbox


def source_id(material_id):
    source, separator, identifier = material_id.partition(":")
    if not separator or source not in {"inbox", "asset"}:
        raise Problem(422, "invalid_material_id", "资料标识格式无效")
    try:
        identifier = str(UUID(identifier))
    except ValueError:
        raise Problem(422, "invalid_material_id", "资料标识格式无效") from None
    return source, identifier


def _kind(metadata, version, capture_id):
    if capture_id:
        return "capture"
    if version:
        return assets.media_kind(version["media_type"])
    return "link" if metadata.get("material_kind") == "link" else "note"


def get_material(ctx, material_id, *, detail=False):
    source, identifier = source_id(material_id)
    if source == "inbox":
        row = inbox.get_item(ctx.db, ctx.actor, identifier)
        value = inbox.detail(ctx.db, row)
        metadata = value["metadata"]
        version_id = value["asset_version_id"]
        version = assets.get_version(ctx.db, ctx.actor, version_id) if version_id else None
        permitted = set(filter_projects(ctx.db, ctx.actor))
        result = {"id": f"inbox:{identifier}", "source": source, "source_id": identifier,
            "revision": value["revision"], "title": value["title"], "owner_id": value["owner_id"],
            "project_ids": [p for p in value["project_ids"] if p in permitted],
            "visibility": "private", "state": value["state"], "created_at": value["created_at"],
            "asset_version_id": version_id, "capture_session_id": value["capture_session_id"],
            "collection_group_id": metadata.get("collection_group_id") if isinstance(metadata.get("collection_group_id"), str) else None,
            "kind": _kind(metadata, version, value["capture_session_id"]),
            "media_type": version["media_type"] if version else None,
            "size": version["size"] if version else None}
        text = metadata.get("note", "")
        text = text if isinstance(text, str) else ""
        source_reference = value["source_reference"]
    else:
        value = assets.get_asset(ctx.db, ctx.actor, identifier)
        version_id = value["current_version_id"]
        version = assets.get_version(ctx.db, ctx.actor, version_id) if version_id else None
        result = {"id": f"asset:{identifier}", "source": source, "source_id": identifier,
            "revision": value["revision"], "title": value["filename"], "owner_id": value["owner_id"],
            "project_ids": assets.material_project_ids(ctx.db, ctx.actor, identifier),
            "visibility": "private" if value["audience"] == "private" else "team",
            "state": value["status"], "created_at": value["created_at"],
            "asset_version_id": version_id, "capture_session_id": None,
            "collection_group_id": None, "kind": _kind({}, version, None),
            "media_type": version["media_type"] if version else None,
            "size": version["size"] if version else None}
        text, source_reference = None, None
    if detail:
        result.update(text=text, source_reference=source_reference,
            download_path=f"/v1/assets/versions/{version_id}/download" if version_id else None,
            processing_path=f"/v1/assets/versions/{version_id}/processing-results" if version_id else None,
            capture_path=f"/v1/capture/sessions/{result['capture_session_id']}" if result["capture_session_id"] else None,
            editable=source == "inbox", customer_publication="requires_release")
    return result


def list_materials(ctx, *, project_id=None, kind=None, query=None, unassigned=False,
                   after=None, limit=50):
    ctx.require("private.read", owner_id=ctx.actor.id)
    if project_id:
        ctx.require("project.read", project_id)
    filters = dict(project_id=project_id, kind=kind, query=query, unassigned=unassigned)
    merged = union_all(inbox.material_query(ctx.actor, **filters), assets.material_query(ctx.actor,
        filter_projects(ctx.db, ctx.actor), inbox.material_version_query(ctx.actor), **filters)).subquery()
    statement = select(merged.c.source_id, merged.c.source, merged.c.created_at)
    if after:
        source, identifier = source_id(after)
        # Resolve the cursor under current access; it cannot name another user's private item.
        cursor = get_material(ctx, after)
        statement = statement.where(tuple_(merged.c.created_at, merged.c.source_id, merged.c.source)
            < tuple_(cursor["created_at"], identifier, source))
    statement = statement.order_by(merged.c.created_at.desc(), merged.c.source_id.desc(), merged.c.source.desc())
    # Sources can expire or be erased between metadata creation and a library read.
    # Scan bounded chunks until the visible page is full, never return their protected metadata.
    found, cursor = [], None
    while len(found) <= limit:
        batch = statement
        if cursor:
            batch = batch.where(tuple_(merged.c.created_at, merged.c.source_id, merged.c.source) < tuple_(*cursor))
        rows = ctx.db.execute(batch.limit(limit + 1)).all()
        for row in rows:
            cursor = (row.created_at, row.source_id, row.source)
            try:
                found.append(get_material(ctx, f"{row.source}:{row.source_id}"))
            except Problem as error:
                if error.status not in {403, 404, 410}:
                    raise
            if len(found) > limit:
                break
        if len(rows) < limit + 1:
            break
    return {"items": found[:limit], "next_cursor": found[limit - 1]["id"] if len(found) > limit else None}

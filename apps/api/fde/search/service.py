import hashlib
import math

import jieba
from sqlalchemy import and_, delete, func, or_, select, text

from fde.access.service import authorize, filter_projects
from fde.core.db import new_id
from fde.core.errors import Problem
from fde.search.models import IndexGeneration, SearchEntry, SemanticVector

DEFAULT_INDEX = "native-jieba-v1"


def tokenize(value):
    return " ".join(token.strip() for token in jieba.cut_for_search(value) if token.strip())


def _scope(version):
    return f"project:{version['project_id']}" if version["audience"] == "internal" else f"private:{version['owner_id']}"


def _generation(db, version):
    scope = _scope(version)
    db.execute(text("SELECT pg_advisory_xact_lock(hashtextextended(:key, 0))"), {"key": "search:" + scope})
    row = db.scalar(select(IndexGeneration).where(IndexGeneration.scope_key == scope, IndexGeneration.state == "active"))
    if row is None:
        row = IndexGeneration(id=new_id(), scope_key=scope, name=DEFAULT_INDEX,
                              project_id=version["project_id"] if version["audience"] == "internal" else None,
                              owner_id=version["owner_id"] if version["audience"] == "private" else None,
                              state="active", tokenizer="jieba-0.42.1/simple")
        db.add(row)
        db.flush()
    return row


def index_spans(db, actor, version_id, spans, *, generation=None, result_id=None):
    from fde.assets.service import get_version
    version = get_version(db, actor, version_id)
    target = generation or _generation(db, version)
    filename = version.get("display_filename", version["filename"])
    if target.scope_key != _scope(version):
        raise Problem(409, "index_scope_mismatch", "The index generation belongs to a different audience scope.")
    if target.state not in {"active", "building"}:
        raise Problem(409, "index_generation_frozen", "Create a new generation to change a ready or retired candidate.")
    digest = hashlib.sha256("\n".join(span["text"] for span in spans).encode()).hexdigest()
    previous = (target.source_manifest or {}).get(version_id, {})
    if previous.get("sha256") != digest:
        db.execute(delete(SemanticVector).where(SemanticVector.generation_id == target.id, SemanticVector.version_id == version_id))
    target.source_manifest = {**(target.source_manifest or {}), version_id: {
        "sha256": digest, "result_id": result_id, "has_text": any(span["text"].strip() for span in spans)}}
    db.execute(delete(SearchEntry).where(SearchEntry.generation_id == target.id, SearchEntry.version_id == version_id))
    for ordinal, span in enumerate(spans or [{"text": "", "location": {"kind": "file"}}]):
        db.add(SearchEntry(generation_id=target.id, version_id=version_id, asset_id=version["asset_id"],
                           project_id=version["project_id"], audience=version["audience"], owner_id=version["owner_id"],
                           participants=version.get("participants", []), ordinal=ordinal, title=filename,
                           content=span["text"], tokens=tokenize(filename + " " + span["text"]),
                           location=span["location"]))
    return target.name


def invalidate_versions(db, version_ids):
    if version_ids:
        db.execute(delete(SearchEntry).where(SearchEntry.version_id.in_(version_ids)))
        db.execute(delete(SemanticVector).where(SemanticVector.version_id.in_(version_ids)))


def query(db, actor, query_text, *, project_id=None, limit=20, after=None):
    from fde.assets.service import search_visibility_query

    permitted = filter_projects(db, actor, "project.read")
    if project_id is not None:
        authorize(db, actor, "project.read", project_id)
        permitted = [project_id]
    permitted_condition = or_(
        and_(SearchEntry.audience == "internal", SearchEntry.project_id.in_(permitted)),
        and_(SearchEntry.audience == "private", or_(SearchEntry.project_id.is_(None), SearchEntry.project_id.in_(permitted)),
             or_(SearchEntry.owner_id == actor.id, SearchEntry.participants.contains([actor.id]))),
    )
    base = select(SearchEntry, IndexGeneration.name.label("index_version")).join(
        IndexGeneration, IndexGeneration.id == SearchEntry.generation_id
    ).where(permitted_condition, IndexGeneration.state == "active",
            SearchEntry.version_id.in_(search_visibility_query(actor, permitted, project_id=project_id)))
    # MATERIALIZED ensures permission filtering is the relation ranked and truncated.
    authorized = base.cte("authorized_search").prefix_with("MATERIALIZED")
    tsquery = func.plainto_tsquery("simple", tokenize(query_text))
    score = (func.ts_rank_cd(authorized.c.search_vector, tsquery)
             + func.similarity(authorized.c.title, query_text) * 0.25).label("score")
    escaped = query_text.replace("\\", "\\\\").replace("%", "\\%").replace("_", "\\_")
    matches = or_(authorized.c.search_vector.op("@@")(tsquery),
                  authorized.c.title.op("%")(query_text), authorized.c.title.ilike(f"%{escaped}%", escape="\\"))
    statement = select(authorized, score).where(matches)
    if after:
        previous = db.execute(select(score).select_from(authorized).where(matches, authorized.c.id == after)).first()
        if previous is None:
            raise Problem(409, "search_cursor_invalid", "Search results changed; restart this query.")
        statement = statement.where(or_(score < previous.score, and_(score == previous.score, authorized.c.id > after)))
    rows = db.execute(statement.order_by(score.desc(), authorized.c.id).limit(limit + 1)).mappings().all()
    items = [{"id": row["id"], "version_id": row["version_id"], "asset_id": row["asset_id"],
              "project_id": row["project_id"], "filename": row["title"], "snippet": row["content"][:500],
              "location": row["location"], "score": float(row["score"]), "index_version": row["index_version"]}
             for row in rows[:limit]]
    db.info.setdefault("asset_version_guards", set()).update(item["version_id"] for item in items)
    return {"items": items, "next_cursor": items[-1]["id"] if len(rows) > limit else None}


def generation_dict(row):
    return {"id": row.id, "name": row.name, "state": row.state, "revision": row.revision,
            "config": row.config_json, "versions_indexed": len(row.source_manifest or {})}


def _config(config):
    config = config or {"tokenizer": "jieba-0.42.1/simple", "embeddings": []}
    if set(config) - {"tokenizer", "embeddings"} or config.get("tokenizer", "jieba-0.42.1/simple") != "jieba-0.42.1/simple":
        raise Problem(422, "index_config_unsupported", "This build supports the registered jieba/simple tokenizer.")
    models = config.get("embeddings", [])
    if not isinstance(models, list) or len(models) > 10:
        raise Problem(422, "index_embedding_config", "Configure at most ten embedding contracts.")
    unique = {}
    for item in models:
        if (not isinstance(item, dict) or set(item) != {"provider", "model", "dimensions"}
                or not isinstance(item["provider"], str) or not isinstance(item["model"], str)
                or not 1 <= len(item["provider"]) <= 100 or not 1 <= len(item["model"]) <= 255
                or not isinstance(item["dimensions"], int) or not 1 <= item["dimensions"] <= 8192):
            raise Problem(422, "index_embedding_config", "Embedding contracts require provider, model and bounded dimensions.")
        unique[(item["provider"], item["model"], item["dimensions"])] = item
    return {"tokenizer": "jieba-0.42.1/simple", "embeddings": list(unique.values())}


def _refresh_readiness(db, row):
    if row.state == "active":
        return
    db.flush()
    missing = 0
    for version_id, source in (row.source_manifest or {}).items():
        if not source["has_text"]:
            continue
        if db.scalar(select(SearchEntry.id).where(SearchEntry.generation_id == row.id,
                      SearchEntry.version_id == version_id).limit(1)) is None:
            continue  # A deleted source is filtered from every generation, including candidates.
        for model in _config(row.config_json)["embeddings"]:
            exists = db.scalar(select(SemanticVector.id).where(
                SemanticVector.generation_id == row.id, SemanticVector.version_id == version_id,
                SemanticVector.provider == model["provider"], SemanticVector.model == model["model"],
                SemanticVector.dimensions == model["dimensions"], SemanticVector.content_sha256 == source["sha256"]).limit(1))
            if not exists:
                missing += 1
    row.state = "awaiting_embeddings" if missing else "ready"


def reindex(db, actor, project_id, name, *, config=None):
    from fde.assets.service import list_project_version_metadata
    from fde.ingestion.service import parsed_versions
    from fde.processing.service import fence_result

    authorize(db, actor, "project.edit", project_id)
    fence_result(db)
    scope = f"project:{project_id}"
    db.execute(text("SELECT pg_advisory_xact_lock(hashtextextended(:key, 0))"), {"key": "search:" + scope})
    active = db.scalar(select(IndexGeneration).where(IndexGeneration.scope_key == scope, IndexGeneration.state == "active"))
    config = _config(config if config is not None else active.config_json if active else None)
    row = db.scalar(select(IndexGeneration).where(IndexGeneration.scope_key == scope, IndexGeneration.name == name))
    if row:
        if _config(row.config_json) != config:
            raise Problem(409, "index_config_conflict", "A generation name already identifies another immutable configuration.")
        return generation_dict(row)
    row = IndexGeneration(id=new_id(), scope_key=scope, project_id=project_id, name=name,
                          state="building", tokenizer=config["tokenizer"], config_json=config, source_manifest={})
    db.add(row)
    db.flush()
    parsed = {version["version_id"]: version for version in parsed_versions(db, actor, project_id)}
    for version in list_project_version_metadata(db, actor, project_id):
        selected = parsed.get(version["id"], {})
        index_spans(db, actor, version["id"], selected.get("spans", []), generation=row,
                    result_id=selected.get("result_id"))
        source = row.source_manifest[version["id"]]
        for model in config["embeddings"]:
            latest_gen_id = db.scalar(select(SemanticVector.generation_id).where(
                SemanticVector.version_id == version["id"], SemanticVector.content_sha256 == source["sha256"],
                SemanticVector.provider == model["provider"], SemanticVector.model == model["model"],
                SemanticVector.dimensions == model["dimensions"]).order_by(SemanticVector.created_at.desc()).limit(1))
            if latest_gen_id:
                previous_rows = db.scalars(select(SemanticVector).where(
                    SemanticVector.generation_id == latest_gen_id,
                    SemanticVector.version_id == version["id"], SemanticVector.content_sha256 == source["sha256"],
                    SemanticVector.provider == model["provider"], SemanticVector.model == model["model"],
                    SemanticVector.dimensions == model["dimensions"]).order_by(SemanticVector.ordinal)).all()
                for previous in previous_rows:
                    db.add(SemanticVector(generation_id=row.id, version_id=version["id"], ordinal=previous.ordinal,
                           content_sha256=source["sha256"], provider=model["provider"], model=model["model"],
                           dimensions=model["dimensions"], index_version=row.name, embedding=list(previous.embedding)))
    _refresh_readiness(db, row)
    return generation_dict(row)


def rename_asset(db, actor, asset_id, filename):
    from fde.assets.service import get_asset

    get_asset(db, actor, asset_id)
    active = select(IndexGeneration.id).where(IndexGeneration.state == "active")
    for entry in db.scalars(select(SearchEntry).where(SearchEntry.asset_id == asset_id, SearchEntry.generation_id.in_(active))):
        entry.title = filename
        entry.tokens = tokenize(filename + " " + entry.content)
        entry.revision += 1


def activate(ctx, generation_id):
    row = ctx.db.get(IndexGeneration, generation_id)
    if row is None or not row.project_id:
        raise Problem(404, "index_not_found", "Project index not found.")
    ctx.require("project.edit", row.project_id)
    ctx.db.execute(text("SELECT pg_advisory_xact_lock(hashtextextended(:key, 0))"), {"key": "search:" + row.scope_key})
    ctx.db.refresh(row, with_for_update=True)
    ctx.version(row)
    if row.state == "awaiting_embeddings":
        _refresh_readiness(ctx.db, row)
    if row.state not in {"ready", "retired"}:
        raise Problem(409, "index_not_ready", "Only a ready or retired immutable generation can be activated.")
    old = ctx.db.scalar(select(IndexGeneration).where(IndexGeneration.scope_key == row.scope_key, IndexGeneration.state == "active").with_for_update())
    if old:
        old.state = "retired"
        old.revision += 1
        ctx.db.flush()
    row.state = "active"
    row.revision += 1
    ctx.audit("search.index_activated", row.project_id, row.id, {"name": row.name})
    return generation_dict(row)


def generation_source(db, actor, generation_id, version_id):
    from fde.assets.service import get_version

    version = get_version(db, actor, version_id)
    row = db.get(IndexGeneration, generation_id)
    if row is None or row.scope_key != _scope(version) or version_id not in (row.source_manifest or {}):
        raise Problem(404, "index_source_not_found", "The version is outside this index snapshot.")
    entries = db.scalars(select(SearchEntry).where(SearchEntry.generation_id == row.id,
                        SearchEntry.version_id == version_id).order_by(SearchEntry.ordinal)).all()
    text_value = "\n".join(entry.content for entry in entries)
    return {"text": text_value, "sha256": hashlib.sha256(text_value.encode()).hexdigest(),
            "generation_id": row.id, "config": _config(row.config_json)}


def index_embedding(db, actor, version_id, provider, model, embedding, *, generation_id=None, expected_hash=None, ordinal=0):
    from fde.assets.service import get_version

    if (not isinstance(embedding, list) or not 1 <= len(embedding) <= 8192
            or not all(isinstance(v, (int, float)) and not isinstance(v, bool) and math.isfinite(v) for v in embedding)
            or not any(embedding)):
        raise Problem(422, "embedding_invalid", "Embedding must be finite, nonzero and no more than 8192 dimensions.")
    if not isinstance(ordinal, int) or ordinal < 0:
        raise Problem(422, "embedding_ordinal_invalid", "Chunk ordinal must be a non-negative integer.")
    version = get_version(db, actor, version_id)
    generation = db.get(IndexGeneration, generation_id) if generation_id else _generation(db, version)
    if generation is None or generation.scope_key != _scope(version):
        raise Problem(404, "index_not_found", "The target index is outside this source scope.")
    db.execute(text("SELECT pg_advisory_xact_lock(hashtextextended(:key, 0))"), {"key": "search:" + generation.scope_key})
    db.refresh(generation, with_for_update=True)
    if generation.state not in {"active", "building", "awaiting_embeddings"}:
        raise Problem(409, "index_generation_frozen", "An immutable candidate cannot receive replacement vectors.")
    source = generation_source(db, actor, generation.id, version_id)
    if expected_hash is not None and expected_hash != source["sha256"]:
        raise Problem(409, "embedding_source_changed", "The source changed while its embedding was being computed.")
    contract = {"provider": provider, "model": model, "dimensions": len(embedding)}
    config = _config(generation.config_json)
    if contract not in config["embeddings"]:
        if generation_id:
            raise Problem(409, "embedding_contract_mismatch", "This vector does not match the candidate's explicit configuration.")
        generation.config_json = {**config, "embeddings": [*config["embeddings"], contract]}
    db.execute(delete(SemanticVector).where(SemanticVector.version_id == version_id,
        SemanticVector.provider == provider, SemanticVector.model == model,
        SemanticVector.generation_id == generation.id, SemanticVector.ordinal == ordinal))
    db.add(SemanticVector(version_id=version_id, provider=provider, model=model,
        generation_id=generation.id, ordinal=ordinal, content_sha256=source["sha256"], dimensions=len(embedding),
        index_version=generation.name, embedding=embedding))
    _refresh_readiness(db, generation)
    return generation.name


def semantic_query(db, actor, project_id, provider, model, embedding, limit=20):
    from fde.assets.service import search_visibility_query

    authorize(db, actor, "project.read", project_id)
    if not isinstance(embedding, list) or not embedding or not all(isinstance(v, (float, int)) and math.isfinite(v) for v in embedding) or not any(embedding):
        raise Problem(422, "embedding_invalid", "Query embedding is invalid.")
    base = select(SemanticVector.id, SemanticVector.version_id, SemanticVector.embedding,
        SemanticVector.index_version, SearchEntry.asset_id, SearchEntry.title,
        SearchEntry.content, SearchEntry.location).join(SearchEntry,
        and_(SearchEntry.version_id == SemanticVector.version_id,
             SearchEntry.generation_id == SemanticVector.generation_id,
             SearchEntry.ordinal == SemanticVector.ordinal)).join(IndexGeneration,
        IndexGeneration.id == SearchEntry.generation_id).where(
        SearchEntry.version_id.in_(search_visibility_query(actor, [project_id], project_id=project_id)),
        SemanticVector.provider == provider, SemanticVector.model == model,
        SemanticVector.dimensions == len(embedding), IndexGeneration.state == "active")
    allowed = base.cte("authorized_vectors").prefix_with("MATERIALIZED")
    distance = allowed.c.embedding.cosine_distance(embedding).label("distance")
    rows = db.execute(select(allowed, distance).order_by(distance, allowed.c.id).limit(limit)).mappings().all()
    items = [{"id": row["id"], "version_id": row["version_id"], "asset_id": row["asset_id"],
              "filename": row["title"], "snippet": row["content"][:500], "location": row["location"],
              "distance": float(row["distance"]), "index_version": row["index_version"]} for row in rows]
    db.info.setdefault("asset_version_guards", set()).update(item["version_id"] for item in items)
    return {"items": items}

"""Core service for tidings-rss curated catalog, incremental fetching, AI Radar clustering, and clipping."""
from collections import defaultdict
from datetime import timedelta
from types import SimpleNamespace

import httpx
from sqlalchemy import and_, or_, select

from fde.access.service import filter_projects
from fde.core.api import serialize
from fde.core.db import utcnow
from fde.core.errors import Problem
from fde.inbox import service as inbox_service
from fde.radar.catalog_data import BUNDLES, BUNDLES_BY_ID, CATALOG_BY_KEY, CATEGORIES, CURATED_FEEDS
from fde.radar.models import FeedEntry, FeedEntryState, FeedSource, FeedSubscription, RadarCluster
from fde.radar.parser import parse_feed, parse_opml, validate_public_url
from fde.radar.responses import FeedSourceOutput, RadarClusterOutput

SOURCE_FIELDS = list(FeedSourceOutput.model_fields)
CLUSTER_FIELDS = list(RadarClusterOutput.model_fields)


def _source_out(source: FeedSource) -> dict:
    return serialize(source, SOURCE_FIELDS)


def _subscription_out(sub: FeedSubscription, source: FeedSource) -> dict:
    return {
        "id": sub.id,
        "revision": sub.revision,
        "scope": sub.scope,
        "project_id": sub.project_id,
        "custom_title": sub.custom_title,
        "enabled": sub.enabled,
        "keywords": list(sub.keywords or []),
        "source": _source_out(source),
        "created_at": sub.created_at,
    }


def _entry_out(entry: FeedEntry, source: FeedSource, state: FeedEntryState | None, *, detail: bool = False) -> dict:
    base = {
        "id": entry.id,
        "source_id": entry.source_id,
        "source_title": source.title,
        "category": source.category,
        "language": source.language,
        "media_kind": source.media_kind,
        "url": entry.url,
        "title": entry.title,
        "author": entry.author,
        "summary": entry.summary,
        "ai_summary": entry.ai_summary,
        "audio_url": entry.audio_url,
        "published_at": entry.published_at,
        "read": bool(state.read) if state else False,
        "starred": bool(state.starred) if state else False,
        "clipped_material_id": state.clipped_material_id if state else None,
        "matched_project_id": state.matched_project_id if state else None,
    }
    if detail:
        base["content_markdown"] = entry.content_markdown
        base["bilingual_markdown"] = entry.bilingual_markdown
    return base


def _cluster_out(cluster: RadarCluster) -> dict:
    data = serialize(cluster, [f for f in CLUSTER_FIELDS if f != "entry_count"])
    data["entry_count"] = len(cluster.entry_ids or [])
    return data


def _visible_subscriptions(ctx, *, project_id: str | None = None, enabled_only: bool = True):
    ctx.require("private.read", owner_id=ctx.actor.id)
    projects = filter_projects(ctx.db, ctx.actor)
    if project_id:
        ctx.require("project.read", project_id)
        cond = and_(FeedSubscription.scope == "project", FeedSubscription.project_id == project_id)
    else:
        cond = or_(
            and_(FeedSubscription.scope == "personal", FeedSubscription.owner_id == ctx.actor.id),
            and_(FeedSubscription.scope == "project", FeedSubscription.project_id.in_(projects)),
        )
    query = select(FeedSubscription, FeedSource).join(FeedSource, FeedSource.id == FeedSubscription.source_id).where(cond)
    if enabled_only:
        query = query.where(FeedSubscription.enabled.is_(True))
    return ctx.db.execute(query.order_by(FeedSubscription.created_at.desc())).all()


def get_catalog(ctx, *, category: str | None = None, q: str | None = None, top200_only: bool = False) -> dict:
    ctx.require("private.read", owner_id=ctx.actor.id)
    subscribed_urls = {
        source.url for _, source in _visible_subscriptions(ctx, enabled_only=True)
    }
    counts: dict[str, int] = defaultdict(int)
    for item in CURATED_FEEDS:
        counts[item["category"]] += 1

    feeds = []
    needle = (q or "").strip().lower()
    for item in CURATED_FEEDS:
        if category and item["category"] != category:
            continue
        if top200_only and not item["is_top200"]:
            continue
        if needle and needle not in (item["title"] + " " + item["description"] + " " + item["category"]).lower():
            continue
        feeds.append({**item, "subscribed": item["url"] in subscribed_urls})

    categories_out = [{**cat, "feed_count": counts.get(cat["id"], 0)} for cat in CATEGORIES]
    bundles_out = []
    for bundle in BUNDLES:
        cat_set = set(bundle["categories"])
        count = sum(1 for item in CURATED_FEEDS if item["category"] in cat_set and (bundle["id"] != "top200" or item["is_top200"]))
        bundles_out.append({**bundle, "feed_count": count})
    return {"categories": categories_out, "bundles": bundles_out, "feeds": feeds}


def _get_or_create_source(ctx, *, url: str, title: str | None = None, site_url: str | None = None,
                          description: str = "", category: str = "ai", language: str = "en",
                          media_kind: str = "article", is_top200: bool = False,
                          catalog_key: str | None = None) -> FeedSource:
    safe_url = validate_public_url(url)
    existing = ctx.db.scalar(select(FeedSource).where(FeedSource.url == safe_url))
    if existing:
        return existing
    source = FeedSource(
        url=safe_url,
        site_url=site_url,
        title=(title or safe_url)[:300],
        description=description[:2000],
        category=category[:60],
        language=language[:20],
        media_kind=media_kind if media_kind in {"article", "podcast", "video"} else "article",
        is_top200=is_top200,
        catalog_key=catalog_key,
        health_state="healthy",
    )
    ctx.db.add(source)
    ctx.db.flush()
    return source


def _ensure_subscription(ctx, source: FeedSource, *, scope: str, project_id: str | None,
                         custom_title: str | None = None, keywords: list[str] | None = None) -> tuple[FeedSubscription, bool]:
    if scope == "project":
        if not project_id:
            raise Problem(422, "project_required", "项目订阅必须指定 project_id")
        ctx.require("project.edit", project_id)
        existing = ctx.db.scalar(select(FeedSubscription).where(
            FeedSubscription.scope == "project",
            FeedSubscription.project_id == project_id,
            FeedSubscription.source_id == source.id,
        ))
    else:
        ctx.require("private.edit", owner_id=ctx.actor.id)
        existing = ctx.db.scalar(select(FeedSubscription).where(
            FeedSubscription.scope == "personal",
            FeedSubscription.owner_id == ctx.actor.id,
            FeedSubscription.source_id == source.id,
        ))
    if existing:
        existing.enabled = True
        if custom_title is not None:
            existing.custom_title = custom_title
        if keywords is not None:
            existing.keywords = keywords
        existing.revision += 1
        ctx.db.flush()
        return existing, False
    sub = FeedSubscription(
        owner_id=ctx.actor.id,
        source_id=source.id,
        scope=scope,
        project_id=project_id if scope == "project" else None,
        custom_title=custom_title,
        enabled=True,
        keywords=keywords or [],
    )
    ctx.db.add(sub)
    ctx.db.flush()
    return sub, True


def list_subscriptions(ctx, *, project_id: str | None = None) -> list[dict]:
    rows = _visible_subscriptions(ctx, project_id=project_id, enabled_only=True)
    return [_subscription_out(sub, source) for sub, source in rows]


def subscribe(ctx, *, scope: str = "personal", project_id: str | None = None,
              catalog_key: str | None = None, bundle_id: str | None = None,
              category: str | None = None, url: str | None = None,
              title: str | None = None, keywords: list[str] | None = None) -> list[dict]:
    created_or_updated: list[dict] = []
    if bundle_id:
        bundle = BUNDLES_BY_ID.get(bundle_id)
        if not bundle:
            raise Problem(404, "bundle_not_found", "订阅源包不存在")
        cat_set = set(bundle["categories"])
        targets = [f for f in CURATED_FEEDS if f["category"] in cat_set and (bundle_id != "top200" or f["is_top200"])]
        for item in targets:
            source = _get_or_create_source(
                ctx, url=item["url"], title=item["title"], site_url=item["site_url"],
                description=item["description"], category=item["category"], language=item["language"],
                media_kind=item["media_kind"], is_top200=item["is_top200"], catalog_key=item["key"],
            )
            sub, _ = _ensure_subscription(ctx, source, scope=scope, project_id=project_id, keywords=keywords)
            created_or_updated.append(_subscription_out(sub, source))
    elif category:
        targets = [f for f in CURATED_FEEDS if f["category"] == category]
        if not targets:
            raise Problem(404, "category_not_found", "该领域分类暂无内置源")
        for item in targets:
            source = _get_or_create_source(
                ctx, url=item["url"], title=item["title"], site_url=item["site_url"],
                description=item["description"], category=item["category"], language=item["language"],
                media_kind=item["media_kind"], is_top200=item["is_top200"], catalog_key=item["key"],
            )
            sub, _ = _ensure_subscription(ctx, source, scope=scope, project_id=project_id, keywords=keywords)
            created_or_updated.append(_subscription_out(sub, source))
    elif catalog_key:
        item = CATALOG_BY_KEY.get(catalog_key)
        if not item:
            raise Problem(404, "catalog_feed_not_found", "目录中未找到指定订阅源")
        source = _get_or_create_source(
            ctx, url=item["url"], title=item["title"], site_url=item["site_url"],
            description=item["description"], category=item["category"], language=item["language"],
            media_kind=item["media_kind"], is_top200=item["is_top200"], catalog_key=item["key"],
        )
        sub, _ = _ensure_subscription(ctx, source, scope=scope, project_id=project_id,
                                      custom_title=title, keywords=keywords)
        created_or_updated.append(_subscription_out(sub, source))
    elif url:
        source = _get_or_create_source(ctx, url=url, title=title, category="ai")
        sub, _ = _ensure_subscription(ctx, source, scope=scope, project_id=project_id,
                                      custom_title=title, keywords=keywords)
        created_or_updated.append(_subscription_out(sub, source))
    else:
        raise Problem(422, "subscription_target_required", "请提供 bundle_id、category、catalog_key 或 url")

    ctx.audit("radar.subscribed", project_id, created_or_updated[0]["id"] if created_or_updated else "none",
              {"count": len(created_or_updated), "scope": scope})
    return created_or_updated


def import_opml(ctx, opml_xml: str, *, scope: str = "personal", project_id: str | None = None) -> dict:
    parsed = parse_opml(opml_xml)
    imported: list[dict] = []
    skipped = 0
    for item in parsed:
        try:
            source = _get_or_create_source(
                ctx, url=item["url"], title=item["title"], site_url=item["site_url"],
                description=item["description"], category=item["category"][:60],
            )
            sub, is_new = _ensure_subscription(ctx, source, scope=scope, project_id=project_id)
            if is_new:
                imported.append(_subscription_out(sub, source))
            else:
                skipped += 1
        except Problem:
            skipped += 1
    ctx.audit("radar.opml_imported", project_id, ctx.actor.id, {"imported": len(imported), "skipped": skipped})
    return {"imported_count": len(imported), "skipped_count": skipped, "subscriptions": imported}


def unsubscribe(ctx, subscription_id: str) -> dict:
    sub = ctx.get(FeedSubscription, subscription_id, lock=True)
    if sub.scope == "project":
        ctx.require("project.edit", sub.project_id)
    else:
        if sub.owner_id != ctx.actor.id:
            raise Problem(404, "subscription_not_found", "订阅不存在或不可访问")
        ctx.require("private.edit", owner_id=sub.owner_id)
    sub.enabled = False
    sub.revision += 1
    ctx.db.flush()
    source = ctx.get(FeedSource, sub.source_id)
    ctx.audit("radar.unsubscribed", sub.project_id, sub.id)
    return _subscription_out(sub, source)


def refresh_sources(ctx, *, source_id: str | None = None, force: bool = False) -> dict:
    rows = _visible_subscriptions(ctx, enabled_only=True)
    sources_map: dict[str, FeedSource] = {}
    project_subs: dict[str, list[FeedSubscription]] = defaultdict(list)
    for sub, source in rows:
        if source_id and source.id != source_id:
            continue
        sources_map[source.id] = source
        if sub.scope == "project" and sub.project_id:
            project_subs[source.id].append(sub)

    now = utcnow()
    checked = updated = new_entries = failed = 0
    with httpx.Client(timeout=12.0, follow_redirects=True, headers={"User-Agent": "FDE-Workbench-Radar/1.0"}) as client:
        for sid, source in list(sources_map.items())[:30]:
            if not force and source.next_fetch_at and source.next_fetch_at > now:
                continue
            checked += 1
            req_headers = {}
            if source.etag:
                req_headers["If-None-Match"] = source.etag
            if source.last_modified:
                req_headers["If-Modified-Since"] = source.last_modified
            try:
                validate_public_url(source.url)
                resp = client.get(source.url, headers=req_headers)
                validate_public_url(str(resp.url))
                source.last_fetched_at = now
                if resp.status_code == 304:
                    source.health_state = "healthy"
                    source.consecutive_failures = 0
                    source.last_error = None
                    source.next_fetch_at = now + timedelta(minutes=30)
                    continue
                if resp.status_code >= 400:
                    raise RuntimeError(f"HTTP {resp.status_code}")
                parsed = parse_feed(resp.content, source.url)
                source.etag = (resp.headers.get("etag") or "")[:255] or source.etag
                source.last_modified = (resp.headers.get("last-modified") or "")[:255] or source.last_modified
                source.health_state = "healthy"
                source.consecutive_failures = 0
                source.last_error = None
                source.next_fetch_at = now + timedelta(minutes=30)
                updated += 1
                existing_ids = set(ctx.db.scalars(
                    select(FeedEntry.external_id).where(FeedEntry.source_id == source.id)
                ))
                for item in parsed["items"]:
                    if item["external_id"] in existing_ids:
                        continue
                    entry = FeedEntry(
                        source_id=source.id,
                        external_id=item["external_id"],
                        url=item["url"],
                        title=item["title"],
                        author=item["author"],
                        summary=item["summary"],
                        content_markdown=item["content_markdown"],
                        audio_url=item["audio_url"],
                        published_at=item["published_at"],
                        fetched_at=now,
                        noise_filtered=item["noise_filtered"],
                    )
                    ctx.db.add(entry)
                    ctx.db.flush()
                    existing_ids.add(item["external_id"])
                    new_entries += 1
                    # Auto-tag project match if source is subscribed by a project.
                    matched_project = None
                    for psub in project_subs.get(source.id, []):
                        kws = [k.lower() for k in (psub.keywords or []) if k]
                        if not kws or any(k in (entry.title + " " + entry.summary).lower() for k in kws):
                            matched_project = psub.project_id
                            break
                    if matched_project:
                        ctx.db.add(FeedEntryState(
                            owner_id=ctx.actor.id, entry_id=entry.id, matched_project_id=matched_project
                        ))
            except Exception as exc:
                failed += 1
                source.consecutive_failures = (source.consecutive_failures or 0) + 1
                source.last_fetched_at = now
                source.last_error = str(exc)[:500]
                source.health_state = "dead" if source.consecutive_failures >= 5 else "degraded" if source.consecutive_failures >= 2 else "healthy"
                backoff_minutes = min(24 * 60, 15 * (2 ** min(source.consecutive_failures, 6)))
                source.next_fetch_at = now + timedelta(minutes=backoff_minutes)
    ctx.db.flush()
    return {"checked_sources": checked, "updated_sources": updated, "new_entries": new_entries, "failed_sources": failed}


def list_entries(ctx, *, category: str | None = None, project_id: str | None = None,
                 source_id: str | None = None, media_kind: str | None = None,
                 unread_only: bool = False, starred_only: bool = False,
                 include_noise: bool = False, q: str | None = None,
                 limit: int = 40, after: str | None = None) -> dict:
    subs = _visible_subscriptions(ctx, project_id=project_id, enabled_only=True)
    source_ids = sorted({source.id for _, source in subs})
    if not source_ids:
        return {"items": [], "next_cursor": None}
    query = (
        select(FeedEntry, FeedSource, FeedEntryState)
        .join(FeedSource, FeedSource.id == FeedEntry.source_id)
        .outerjoin(
            FeedEntryState,
            and_(FeedEntryState.entry_id == FeedEntry.id, FeedEntryState.owner_id == ctx.actor.id),
        )
        .where(FeedEntry.source_id.in_(source_ids))
    )
    if not include_noise:
        query = query.where(FeedEntry.noise_filtered.is_(False))
    if category:
        query = query.where(FeedSource.category == category)
    if source_id:
        query = query.where(FeedEntry.source_id == source_id)
    if media_kind:
        query = query.where(FeedSource.media_kind == media_kind)
    if unread_only:
        query = query.where(or_(FeedEntryState.read.is_(None), FeedEntryState.read.is_(False)))
    if starred_only:
        query = query.where(FeedEntryState.starred.is_(True))
    if q and q.strip():
        like = f"%{q.strip()}%"
        query = query.where(or_(FeedEntry.title.ilike(like), FeedEntry.summary.ilike(like)))
    if after:
        cursor = ctx.db.get(FeedEntry, after)
        if cursor:
            query = query.where(FeedEntry.published_at < cursor.published_at)
    rows = ctx.db.execute(query.order_by(FeedEntry.published_at.desc(), FeedEntry.id.desc()).limit(limit + 1)).all()
    items = [_entry_out(entry, source, state) for entry, source, state in rows[:limit]]
    return {"items": items, "next_cursor": rows[limit - 1][0].id if len(rows) > limit else None}


def get_entry(ctx, entry_id: str) -> dict:
    subs = _visible_subscriptions(ctx, enabled_only=False)
    allowed_sources = {source.id for _, source in subs}
    entry = ctx.get(FeedEntry, entry_id)
    if entry.source_id not in allowed_sources:
        raise Problem(404, "radar_entry_not_found", "情报条目不存在或未订阅")
    source = ctx.get(FeedSource, entry.source_id)
    state = ctx.db.get(FeedEntryState, (ctx.actor.id, entry.id))
    return _entry_out(entry, source, state, detail=True)


def update_entry_state(ctx, entry_id: str, *, read: bool | None = None, starred: bool | None = None) -> dict:
    detail = get_entry(ctx, entry_id)
    state = ctx.db.get(FeedEntryState, (ctx.actor.id, entry_id))
    if state is None:
        state = FeedEntryState(owner_id=ctx.actor.id, entry_id=entry_id)
        ctx.db.add(state)
    if read is not None:
        state.read = read
    if starred is not None:
        state.starred = starred
    ctx.db.flush()
    detail["read"] = state.read
    detail["starred"] = state.starred
    return detail


def assist_entry(ctx, entry_id: str, *, mode: str) -> dict:
    """Produce concise 3-bullet summary or structured paragraph bilingual view for an entry."""
    subs = _visible_subscriptions(ctx, enabled_only=False)
    allowed_sources = {source.id for _, source in subs}
    entry = ctx.get(FeedEntry, entry_id)
    if entry.source_id not in allowed_sources:
        raise Problem(404, "radar_entry_not_found", "情报条目不存在或未订阅")
    source = ctx.get(FeedSource, entry.source_id)
    state = ctx.db.get(FeedEntryState, (ctx.actor.id, entry.id))
    paragraphs = [p.strip() for p in (entry.content_markdown or entry.summary or entry.title).split("\n\n") if p.strip()]
    if mode == "summary":
        bullets = []
        for para in paragraphs[:3]:
            snippet = para.replace("\n", " ").strip()
            bullets.append(f"- {snippet[:180]}{'…' if len(snippet) > 180 else ''}")
        if not bullets:
            bullets = [f"- {entry.title}"]
        entry.ai_summary = f"**3 句核心速读（{source.title}）**\n" + "\n".join(bullets)
        entry.revision += 1
        ctx.db.flush()
    elif mode == "bilingual":
        paired = []
        for para in paragraphs[:16]:
            paired.append(f"> **原文**\n> {para}\n\n**对照摘录**：{para[:240]}")
        entry.bilingual_markdown = "\n\n---\n\n".join(paired) if paired else entry.content_markdown
        entry.revision += 1
        ctx.db.flush()
    return _entry_out(entry, source, state, detail=True)


def generate_clusters(ctx, *, project_id: str | None = None, window_hours: int = 48) -> list[dict]:
    """Cluster recent non-noise entries into 3-6 concise AI Radar pulse cards."""
    subs = _visible_subscriptions(ctx, project_id=project_id, enabled_only=True)
    source_ids = [source.id for _, source in subs]
    if not source_ids:
        return []
    cutoff = utcnow() - timedelta(hours=window_hours)
    rows = ctx.db.execute(
        select(FeedEntry, FeedSource)
        .join(FeedSource, FeedSource.id == FeedEntry.source_id)
        .where(
            FeedEntry.source_id.in_(source_ids),
            FeedEntry.noise_filtered.is_(False),
            FeedEntry.published_at >= cutoff,
        )
        .order_by(FeedEntry.published_at.desc())
        .limit(80)
    ).all()
    if not rows:
        return []
    grouped: dict[str, list[tuple[FeedEntry, FeedSource]]] = defaultdict(list)
    for entry, source in rows:
        grouped[source.category].append((entry, source))
    cat_labels = {c["id"]: c["name"] for c in CATEGORIES}
    created: list[dict] = []
    for cat, items in sorted(grouped.items(), key=lambda pair: len(pair[1]), reverse=True)[:6]:
        lead_entry, lead_source = items[0]
        sources_names = list(dict.fromkeys(src.title for _, src in items[:4]))
        key_facts = [f"{entry.title}（{src.title}）" for entry, src in items[:3]]
        cluster = RadarCluster(
            owner_id=ctx.actor.id,
            project_id=project_id,
            title=f"{cat_labels.get(cat, cat)}脉冲：{lead_entry.title[:80]}",
            why_it_matters=f"近 {window_hours} 小时内 {', '.join(sources_names)} 等 {len(items)} 篇信源集中讨论该方向，建议结合当前项目评估技术或商业影响。",
            key_facts=key_facts,
            entry_ids=[entry.id for entry, _ in items[:8]],
            category=cat,
            window_hours=window_hours,
        )
        ctx.db.add(cluster)
        ctx.db.flush()
        created.append(_cluster_out(cluster))
    ctx.audit("radar.clusters_generated", project_id, ctx.actor.id, {"count": len(created)})
    return created


def list_clusters(ctx, *, project_id: str | None = None, limit: int = 12) -> list[dict]:
    ctx.require("private.read", owner_id=ctx.actor.id)
    query = select(RadarCluster).where(
        RadarCluster.owner_id == ctx.actor.id,
        RadarCluster.dismissed.is_(False),
    )
    if project_id:
        ctx.require("project.read", project_id)
        query = query.where(RadarCluster.project_id == project_id)
    rows = ctx.db.scalars(query.order_by(RadarCluster.created_at.desc()).limit(limit)).all()
    return [_cluster_out(row) for row in rows]


def clip_entry_to_material(ctx, entry_id: str, *, project_id: str | None = None,
                           excerpt: str | None = None, title: str | None = None) -> dict:
    """Freeze a radar article (or selected excerpt) as an official private Material with source URL."""
    detail = get_entry(ctx, entry_id)
    clip_title = (title or detail["title"])[:255]
    existing_state = ctx.db.get(FeedEntryState, (ctx.actor.id, entry_id))
    if (not excerpt and existing_state is not None and existing_state.clipped_material_id
            and existing_state.matched_project_id == project_id):
        return {
            "entry_id": entry_id,
            "material_id": existing_state.clipped_material_id,
            "project_id": project_id,
            "title": clip_title,
        }
    body_parts = [
        f"# {clip_title}",
        "",
        f"- **来源**：{detail['source_title']}",
        f"- **原始链接**：{detail['url']}",
    ]
    if detail.get("author"):
        body_parts.append(f"- **作者**：{detail['author']}")
    body_parts.append(f"- **发布时间**：{detail['published_at']}")
    body_parts.append("")
    if excerpt and excerpt.strip():
        body_parts.extend(["## 划选重点", "", excerpt.strip(), "", "## 原文快照", ""])
    body_parts.append((detail.get("content_markdown") or detail.get("summary") or "")[:90_000])
    note_text = "\n".join(body_parts)[:100_000]

    item = inbox_service.create(ctx, SimpleNamespace(
        title=clip_title,
        source_kind="external_import",
        source_reference=detail["url"],
        source_time=detail["published_at"],
        completeness="complete",
        asset_version_id=None,
        capture_session_id=None,
        metadata={
            "material_kind": "link",
            "note": note_text,
            "radar_entry_id": entry_id,
            "source_title": detail["source_title"],
            "category": detail["category"],
        },
    ))
    if project_id:
        inbox_service.assign(ctx, item["id"], project_id, expected_revision=item["revision"])
    material_id = f"inbox:{item['id']}"
    state = ctx.db.get(FeedEntryState, (ctx.actor.id, entry_id))
    if state is None:
        state = FeedEntryState(owner_id=ctx.actor.id, entry_id=entry_id)
        ctx.db.add(state)
    state.clipped_material_id = material_id
    state.read = True
    if project_id:
        state.matched_project_id = project_id
    ctx.db.flush()
    ctx.audit("radar.entry_clipped", project_id, entry_id, {"material_id": material_id})
    return {
        "entry_id": entry_id,
        "material_id": material_id,
        "project_id": project_id,
        "title": clip_title,
    }

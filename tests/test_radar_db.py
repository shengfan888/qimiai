"""Real PostgreSQL integration tests for Radar, F04 session reassignment, F09 private project search,
F10 OCR page checkpoints, and F11 chunk-level semantic vectors."""
from fde.assets.models import Asset, AssetAssociation, AssetVersion
from fde.core.db import SessionLocal, new_id, utcnow
from fde.ingestion.models import OcrPageCheckpoint
from fde.radar.models import FeedEntry, FeedSource
from fde.search.service import index_embedding, index_spans, query, semantic_query
from sqlalchemy import select


def ok(response):
    assert response.status_code == 200, response.text
    return response.json()


def test_radar_catalog_subscribe_assist_clip_and_unsubscribe(client, headers, project):
    catalog = ok(client.get("/v1/radar/catalog", headers=headers("editor")))
    assert len(catalog["categories"]) == 14
    assert len(catalog["bundles"]) >= 3
    assert len(catalog["feeds"]) > 0

    subscribed = ok(client.post(
        "/v1/radar/subscriptions",
        headers=headers("editor"),
        json={"scope": "project", "project_id": project["id"], "catalog_key": catalog["feeds"][0]["key"]},
    ))
    assert len(subscribed["items"]) == 1
    sub = subscribed["items"][0]
    assert sub["project_id"] == project["id"]

    # Seed a realistic feed entry in PostgreSQL for the subscribed source.
    with SessionLocal.begin() as db:
        source = db.get(FeedSource, sub["source"]["id"])
        assert source is not None
        entry = FeedEntry(
            id=new_id(),
            source_id=source.id,
            external_id="entry-pg-001",
            url="https://example.com/ai-delivery-report",
            title="企业级 AI Agent 私有化交付基准报告",
            author="Research Team",
            summary="本文分析制造与零售客户在私有化 Agent 交付中的三大瓶颈与验收口径。",
            content_markdown="本文分析制造与零售客户在私有化 Agent 交付中的三大瓶颈与验收口径。\n\n核心结论：端到端验收通过率提升 38%。",
            published_at=utcnow(),
            fetched_at=utcnow(),
            noise_filtered=False,
        )
        db.add(entry)
        entry_id = entry.id

    listed = ok(client.get("/v1/radar/entries", params={"project_id": project["id"]}, headers=headers("editor")))
    assert any(item["id"] == entry_id for item in listed["items"])

    # Test bilingual / summary assist persistence.
    assisted = ok(client.post(
        f"/v1/radar/entries/{entry_id}/assist",
        headers=headers("editor"),
        json={"mode": "summary"},
    ))
    assert assisted["ai_summary"]

    # Clip to project Material and verify idempotent second clip returns the same material.
    clipped = ok(client.post(
        f"/v1/radar/entries/{entry_id}/clip",
        headers=headers("editor"),
        json={"project_id": project["id"]},
    ))
    assert clipped["material_id"]
    clipped_again = ok(client.post(
        f"/v1/radar/entries/{entry_id}/clip",
        headers=headers("editor"),
        json={"project_id": project["id"]},
    ))
    assert clipped_again["material_id"] == clipped["material_id"]

    # Unsubscribe cleanly.
    removed = ok(client.delete(f"/v1/radar/subscriptions/{sub['id']}", headers=headers("editor")))
    assert removed["enabled"] is False


def test_session_explicit_project_reassignment_and_isolation(client, headers, actors, project):
    # Create a second project accessible to admin (not editor).
    org = ok(client.post("/v1/customer-orgs", json={"name": "二号客户"}, headers=headers(admin_session=True)))
    project_two = ok(client.post("/v1/projects", json={"name": "二号项目", "customer_org_id": org["id"]}, headers=headers()))

    session_id = new_id()
    snapshot_payload = {
        "sync_sequence": 1,
        "title": "客户诊断会话",
        "agent": "codex",
        "workspace_label": "qimiai",
        "project_id": None,
        "state": "stopped",
        "archived": False,
        "role_name": "方案架构师",
        "model": "gpt-5.4",
        "effort": "high",
        "local_updated_at": "2026-12-01T10:00:00Z",
        "messages": [{"id": "m1", "role": "user", "text": "评估私有化 OCR 架构", "created_at": None}],
    }
    created = ok(client.put(f"/v1/agent-sessions/{session_id}/snapshot", json=snapshot_payload, headers=headers("editor")))
    assert created["project_id"] is None

    # Reassign editor's private session to project 1.
    assigned = ok(client.post(
        f"/v1/agent-sessions/{session_id}/assign",
        json={"project_id": project["id"]},
        headers=headers("editor", revision=created["revision"]),
    ))
    assert assigned["project_id"] == project["id"]
    assert assigned["revision"] == created["revision"] + 1

    # Editor cannot assign their session to project_two (no membership).
    forbidden = client.post(
        f"/v1/agent-sessions/{session_id}/assign",
        json={"project_id": project_two["id"]},
        headers=headers("editor", revision=assigned["revision"]),
    )
    assert forbidden.status_code in (403, 404)

    # Admin cannot reassign editor's private session.
    non_owner = client.post(
        f"/v1/agent-sessions/{session_id}/assign",
        json={"project_id": None},
        headers=headers("admin"),
    )
    assert non_owner.status_code == 404

    # Detach back to personal (None).
    detached = ok(client.post(
        f"/v1/agent-sessions/{session_id}/assign",
        json={"project_id": None},
        headers=headers("editor", revision=assigned["revision"]),
    ))
    assert detached["project_id"] is None


def test_private_associated_asset_search_and_chunk_level_vectors(actors, project):
    editor = actors["editor"]
    viewer = actors["viewer"]

    with SessionLocal.begin() as db:
        asset = Asset(
            id=new_id(),
            project_id=None,
            scope_key=f"private:{editor.id}",
            filename="私有会议纪要.md",
            path="私有会议纪要.md",
            path_key="私有会议纪要.md",
            audience="private",
            owner_id=editor.id,
            participants=[editor.id],
            status="active",
        )
        db.add(asset)
        db.flush()
        version = AssetVersion(
            id=new_id(),
            asset_id=asset.id,
            project_id=None,
            storage_key=f"test/{asset.id}/v1",
            sha256="a" * 64,
            size=128,
            filename="私有会议纪要.md",
            media_type="text/markdown",
            manifest={},
        )
        db.add(version)
        db.flush()
        asset.current_version_id = version.id
        db.add(AssetAssociation(asset_id=asset.id, project_id=project["id"], owner_id=editor.id))
        db.flush()

        # Index 2 spans (ordinal 0 and ordinal 1) for the private asset.
        index_spans(
            db,
            editor,
            version.id,
            [
                {"text": "第一段：星辰工贸私有化交付预算复核。", "location": {"kind": "text", "line": 1}},
                {"text": "第二段：采用百度开源 PP-OCRv5 离线引擎实现发票抽取。", "location": {"kind": "text", "line": 2}},
            ],
        )

        # F09: Editor searching scoped to project finds the privately associated asset; viewer does NOT.
        editor_hits = query(db, editor, "星辰工贸", project_id=project["id"])
        assert any(item["version_id"] == version.id for item in editor_hits["items"])
        viewer_hits = query(db, viewer, "星辰工贸", project_id=project["id"])
        assert not any(item["version_id"] == version.id for item in viewer_hits["items"])

        # F11: Store two distinct chunk-level vectors (ordinal=0 and ordinal=1) for the same version.
        index_embedding(db, editor, version.id, "local-bge", "bge-m3", [1.0, 0.0, 0.0], ordinal=0)
        index_embedding(db, editor, version.id, "local-bge", "bge-m3", [0.0, 1.0, 0.0], ordinal=1)

        # Semantic query matching chunk 1 returns chunk 1's snippet and location!
        sem_hits = semantic_query(db, editor, project["id"], "local-bge", "bge-m3", [0.0, 1.0, 0.0], limit=5)
        assert len(sem_hits["items"]) >= 1
        assert "PP-OCRv5" in sem_hits["items"][0]["snippet"]
        assert sem_hits["items"][0]["location"] == {"kind": "text", "line": 2}

        # F10: OcrPageCheckpoint persists per-page checkpoint without collisions.
        cp1 = OcrPageCheckpoint(
            id=new_id(),
            version_id=version.id,
            page=1,
            provider="rapidocr",
            model="pp-ocrv5",
            spans=[{"text": "第1页识别正文", "location": {"kind": "ocr", "page": 1}}],
            output_json={"text": "第1页识别正文", "engine": "rapidocr-ppocr"},
            is_fixture=False,
        )
        cp2 = OcrPageCheckpoint(
            id=new_id(),
            version_id=version.id,
            page=2,
            provider="rapidocr",
            model="pp-ocrv5",
            spans=[{"text": "第2页识别正文", "location": {"kind": "ocr", "page": 2}}],
            output_json={"text": "第2页识别正文", "engine": "rapidocr-ppocr"},
            is_fixture=False,
        )
        db.add_all([cp1, cp2])
        db.flush()
        saved_cps = db.scalars(
            select(OcrPageCheckpoint)
            .where(OcrPageCheckpoint.version_id == version.id)
            .order_by(OcrPageCheckpoint.page)
        ).all()
        assert [c.page for c in saved_cps] == [1, 2]
        assert saved_cps[1].output_json["text"] == "第2页识别正文"

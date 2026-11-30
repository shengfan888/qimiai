"""Resource closure tests. Models use explicit contract fixtures; no external AI calls."""
import io
from datetime import timedelta

import pytest
from fde.assets.models import Asset
from fde.assets.service import get_version, maintain_lifecycle
from fde.assets.storage import get_store
from fde.core.db import SessionLocal, new_id, utcnow
from fde.core.errors import Problem
from fde.ingestion.models import ProcessingResult
from fde.ingestion.service import get_text_spans, handle_job
from fde.processing.models import Job
from fde.processing.service import complete, job_dict
from fde.search.models import IndexGeneration, SearchEntry, SemanticVector
from fde.search.service import index_embedding, index_spans, reindex, semantic_query
from pypdf import PdfWriter
from sqlalchemy import select
from test_assets import commit, ok, verified_upload
from test_business import _file_version


def process(db, job_id):
    job = db.get(Job, job_id)
    job.state, job.lease_token, job.generation = "leased", new_id(), 1
    job.lease_until = utcnow() + timedelta(seconds=90)
    db.flush()
    db.info["write"] = False
    db.info["job_id"] = job_id
    db.info["job_token"] = job.lease_token
    result = handle_job(db, job_dict(job))
    complete(db, job_id, job.lease_token, result)
    return result


def test_index_switch_preserves_candidates_and_copies_only_matching_vectors(client, headers, actors, project, monkeypatch):
    version = _file_version(project["id"], actors["editor"].id, b"index source")
    spans = [{"text": "原始证据", "location": {"kind": "paragraph", "paragraph": 1}}]
    with SessionLocal.begin() as db:
        row = ProcessingResult(version_id=version["id"], project_id=project["id"], owner_id=actors["editor"].id,
                               audience="internal", kind="parse", status="succeeded", processor_version="fixture-native",
                               spans=spans, warnings=[], output_json={}, is_fixture=True)
        db.add(row)
        db.flush()
        index_spans(db, actors["editor"], version["id"], spans, result_id=row.id)
        index_embedding(db, actors["editor"], version["id"], "fixture", "v1", [1.0, 0.0])
        original = db.scalar(select(IndexGeneration).where(IndexGeneration.state == "active"))
        original_id = original.id
        candidate = reindex(db, actors["editor"], project["id"], "candidate-copy")
        assert candidate["state"] == "ready"
        assert db.scalar(select(SemanticVector.id).where(SemanticVector.generation_id == candidate["id"]))
        saved_ids = list(db.scalars(select(SearchEntry.id).where(SearchEntry.generation_id == candidate["id"])))
    activated = ok(client.post(f"/v1/search/indexes/{candidate['id']}/activate", headers=headers("editor", revision=candidate["revision"])))
    assert activated["state"] == "active"
    with SessionLocal.begin() as db:
        assert saved_ids == list(db.scalars(select(SearchEntry.id).where(SearchEntry.generation_id == candidate["id"])))
        index_spans(db, actors["editor"], version["id"], [{"text": "后来内容", "location": {"kind": "paragraph", "paragraph": 1}}])
        original_revision = db.get(IndexGeneration, original_id).revision
    ok(client.post(f"/v1/search/indexes/{original_id}/activate", headers=headers("editor", revision=original_revision)))
    with SessionLocal.begin() as db:
        assert db.scalar(select(SearchEntry.content).where(SearchEntry.generation_id == original_id)) == "原始证据"
        assert semantic_query(db, actors["viewer"], project["id"], "fixture", "v1", [1.0, 0.0])["items"]
        pending = reindex(db, actors["editor"], project["id"], "new-model", config={
            "embeddings": [{"provider": "fixture", "model": "v2", "dimensions": 2}]})
        assert pending["state"] == "awaiting_embeddings"
    assert client.post(f"/v1/search/indexes/{pending['id']}/activate", headers=headers("editor", revision=pending["revision"])).status_code == 409
    calls = []

    def fixture_gateway(db, actor, project_id, purpose, provider, model, input_data, **kwargs):
        calls.append((purpose, model, input_data["text"]))
        return {"provider": provider, "model": model, "output": [{"embedding": [0.0, 1.0]}], "is_fixture": True}

    monkeypatch.setattr("fde.model_gateway.service.invoke", fixture_gateway)
    job = ok(client.post(f"/v1/assets/versions/{version['id']}/model-jobs", headers=headers("editor"),
                         json={"project_id": project["id"], "purpose": "embedding", "provider": "fixture",
                               "model": "v2", "generation_id": pending["id"]}))
    with SessionLocal.begin() as db:
        process(db, job["id"])
        assert db.get(IndexGeneration, pending["id"]).state == "ready"
    assert calls == [("embedding", "v2", "原始证据")]


def test_asr_adoption_and_correction_keep_old_evidence_immutable(client, headers, actors, project, monkeypatch):
    version = ok(commit(client, headers, verified_upload(client, headers, project["id"], b"bounded audio contract fixture",
                        filename="clip.wav", media_type="audio/wav")))

    def fixture_gateway(db, actor, project_id, purpose, provider, model, input_data, **kwargs):
        assert purpose == "asr" and isinstance(input_data["audio_bytes"], bytes)
        return {"provider": "fixture", "model": "audio-contract", "is_fixture": True,
                "output": {"duration": 2.0, "segments": [{"start": 0.0, "end": 1.5, "text": "金额十五元"}]}}

    monkeypatch.setattr("fde.model_gateway.service.invoke", fixture_gateway)
    job = ok(client.post(f"/v1/assets/versions/{version['id']}/model-jobs", headers=headers("editor"),
                         json={"project_id": project["id"], "purpose": "asr", "provider": "fixture", "model": "audio-contract"}))
    with SessionLocal.begin() as db:
        result = process(db, job["id"])
        assert get_text_spans(db, actors["editor"], version["id"]) == []
    adopted = ok(client.post(f"/v1/ingestion/results/{result['id']}/adopt", headers=headers("editor", revision=1), json={"note": "Contract fixture reviewed"}))
    assert adopted["is_fixture"] is True
    assert adopted["spans"][0]["location"] == {"kind": "time", "start_ms": 0, "end_ms": 1500}
    correction = ok(client.post(f"/v1/ingestion/results/{adopted['id']}/corrections", headers=headers("editor"),
                               json={"text": "金额五十元", "note": "Correct the number"}))
    with SessionLocal.begin() as db:
        assert get_text_spans(db, actors["editor"], version["id"])[0]["text"] == "金额十五元"
    corrected = ok(client.post(f"/v1/ingestion/results/{correction['id']}/adopt", headers=headers("editor", revision=1), json={"note": "Second reviewed fixture"}))
    current = ok(client.get(f"/v1/assets/versions/{version['id']}/processing-results", headers=headers("viewer")))
    assert current["selected_result_id"] == corrected["id"]
    with SessionLocal.begin() as db:
        spans = get_text_spans(db, actors["editor"], version["id"])
        assert spans[0]["text"] == "金额五十元"
        assert spans[0]["locator"]["processing_result_id"] == corrected["id"]
        assert db.get(ProcessingResult, adopted["id"]).spans[0]["text"] == "金额十五元"
        assert version["id"] in db.info["asset_version_guards"]
    # Re-selecting an older immutable result changes the pointer, never timestamp order.
    ok(client.post(f"/v1/ingestion/results/{result['id']}/adopt", headers=headers("editor", revision=1),
                   json={"note": "Select the earlier reviewed version"}))
    current = ok(client.get(f"/v1/assets/versions/{version['id']}/processing-results", headers=headers("viewer")))
    assert current["selected_result_id"] == adopted["id"]


def test_scanned_pdf_uses_isolated_page_render_before_ocr(client, headers, project, monkeypatch):
    writer = PdfWriter()
    writer.add_blank_page(width=200, height=120)
    writer.add_blank_page(width=200, height=120)
    output = io.BytesIO()
    writer.write(output)
    version = ok(commit(client, headers, verified_upload(client, headers, project["id"], output.getvalue(),
                        filename="scan.pdf", media_type="application/pdf")))
    called_pages = []

    def fixture_gateway(db, actor, project_id, purpose, provider, model, input_data, **kwargs):
        import base64
        assert purpose == "ocr" and input_data["content_type"] == "image/png"
        assert base64.b64decode(input_data["image_base64"]).startswith(b"\x89PNG\r\n\x1a\n")
        called_pages.append(input_data["page"])
        return {"provider": provider, "model": model, "is_fixture": True, "output": {"text": "第二页合同样本"}}

    monkeypatch.setattr("fde.model_gateway.service.invoke", fixture_gateway)
    job = ok(client.post(f"/v1/assets/versions/{version['id']}/model-jobs", headers=headers("editor"),
                         json={"project_id": project["id"], "purpose": "ocr", "provider": "fixture", "model": "ocr-contract", "pages": [2]}))
    with SessionLocal.begin() as db:
        result = process(db, job["id"])
        row = db.get(ProcessingResult, result["id"])
        assert row.status == "candidate", row.error_code
        assert row.spans == [{"text": "第二页合同样本", "location": {"kind": "page", "page": 2}}]
    assert called_pages == [2]


def test_expiry_retains_shared_content_then_purges_every_exact_key_version(client, headers, actors, project):
    content = b"shared-retention-fixture"
    first = ok(commit(client, headers, verified_upload(client, headers, project["id"], content, filename="one.txt")))
    second = ok(commit(client, headers, verified_upload(client, headers, project["id"], content, filename="two.txt")))
    with SessionLocal.begin() as db:
        key = get_version(db, actors["editor"], first["id"])["storage_key"]
    store = get_store()
    store.client.put_object(Bucket=store.bucket, Key=key, Body=content)
    store.client.put_object(Bucket=store.bucket, Key=key + "-neighbor", Body=b"must stay")
    policy = {"expires_at": (utcnow() - timedelta(seconds=1)).isoformat(),
              "retain_until": (utcnow() + timedelta(days=1)).isoformat(), "reason": "Explicit retention contract fixture"}
    ok(client.put(f"/v1/assets/{first['asset_id']}/retention", headers=headers(revision=first["asset_revision"]), json=policy))
    assert client.get(f"/v1/assets/versions/{first['id']}/download", headers=headers("viewer")).status_code == 410
    with SessionLocal.begin() as db:
        maintained = maintain_lifecycle(db)
        assert maintained["items"][0]["status"] == "retained"
        assert maintained["events"][0]["payload"] == {"asset_id": first["asset_id"], "deleted": True}
        revision = db.get(Asset, first["asset_id"]).revision
    ok(client.put(f"/v1/assets/{first['asset_id']}/retention", headers=headers(revision=revision), json={**policy, "retain_until": None}))
    with SessionLocal.begin() as db:
        assert maintain_lifecycle(db)["items"][0]["status"] == "shared_retained"
    assert b"".join(store.chunks(key)) == content
    ok(client.delete(f"/v1/assets/{second['asset_id']}", headers=headers("editor", revision=second["asset_revision"])))
    with SessionLocal.begin() as db:
        results = maintain_lifecycle(db)["items"]
        assert sum(item.get("object_versions_deleted", 0) for item in results) >= 2
        assert all(item["status"] == "purged" for item in results)
        with pytest.raises(Problem):
            get_version(db, actors["editor"], first["id"])
    for page in store.client.get_paginator("list_object_versions").paginate(Bucket=store.bucket, Prefix=key):
        assert all(item["Key"] != key for item in page.get("Versions", []) + page.get("DeleteMarkers", []))
    assert b"".join(store.chunks(key + "-neighbor")) == b"must stay"


def test_evidence_rejects_unbounded_or_backward_media_positions():
    from fde.ingestion.evidence import asr_spans

    with pytest.raises(Problem, match="timestamps"):
        asr_spans({"duration": 1, "segments": [{"text": "bad", "start": 0, "end": 2}]})

import base64
import hashlib
import json

from sqlalchemy import select

from fde.core.db import SessionLocal
from fde.core.errors import Problem
from fde.ingestion.models import (
    DerivedArtifact,
    EvidenceSelection,
    OcrPageCheckpoint,
    ProcessingResult,
)
from fde.ingestion.ocr_adapter import is_local_ocr_provider, run_local_ocr
from fde.ingestion.sandbox import run_parser, run_pdf_renderer


def _load_ocr_checkpoint(db, version_id: str, provider: str, model: str, page: int):
    return db.scalar(select(OcrPageCheckpoint).where(
        OcrPageCheckpoint.version_id == version_id,
        OcrPageCheckpoint.provider == provider,
        OcrPageCheckpoint.model == model,
        OcrPageCheckpoint.page == page,
    ))


def _save_ocr_checkpoint(version_id: str, provider: str, model: str, page: int,
                         spans: list, output_json: dict, is_fixture: bool):
    """Commit each completed OCR page independently so a later page failure never discards prior pages."""
    with SessionLocal() as ckpt_db:
        existing = _load_ocr_checkpoint(ckpt_db, version_id, provider, model, page)
        if existing is None:
            ckpt_db.add(OcrPageCheckpoint(
                version_id=version_id, provider=provider, model=model, page=page,
                spans=spans, output_json=output_json, is_fixture=is_fixture,
            ))
            ckpt_db.commit()


def result_dict(row, *, include_content=True):
    result = {key: getattr(row, key) for key in (
        "id", "revision", "version_id", "kind", "status", "processor_version", "provider", "model",
        "warnings", "isolation", "error_code", "index_version", "source_result_id", "is_fixture", "created_at"
    )}
    if include_content:
        result.update(spans=row.spans, output=row.output_json)
    return result


def _result(db, job, version, parsed):
    row = ProcessingResult(version_id=version["id"], project_id=version["project_id"],
                           owner_id=version["owner_id"], audience=version["audience"],
                           job_id=job["id"], kind="parse", status=parsed["status"],
                           processor_version=parsed.get("parser_version", "native-v1"),
                           spans=parsed.get("spans", []), warnings=parsed.get("warnings", []),
                           isolation=parsed.get("isolation"), error_code=parsed.get("error"), output_json={})
    db.add(row)
    db.flush()
    return row


def parse_job(db, job):
    from fde.assets.service import get_version, lock_version_access, read_version_bytes
    from fde.core.config import settings
    from fde.identity.service import get_actor
    from fde.processing.service import fence_result
    from fde.search.service import index_spans

    existing = db.scalar(select(ProcessingResult).where(ProcessingResult.job_id == job["id"]))
    if existing:
        return result_dict(existing, include_content=False)
    actor = get_actor(db, job["actor_id"])
    version_id = job["payload"]["version_id"]
    version = get_version(db, actor, version_id)
    if version["size"] > getattr(settings, "parser_max_bytes", 50 * 1024**2):
        parsed = {"status": "failed", "error": "input_size_limit", "warnings": [{"code": "original_retained"}], "spans": []}
    else:
        parsed = run_parser(read_version_bytes(db, actor, version_id), version["filename"])
    # Lock the original until derived writes commit. Deletion or revocation cannot be
    # ignored just because parsing began earlier; no stale identity-map authorization.
    fence_result(db)
    version = lock_version_access(db, actor, version_id)
    row = _result(db, job, version, parsed)
    if row.status == "succeeded":
        selected = selected_evidence(db, actor, version_id)
        row.index_version = index_spans(db, actor, version_id, selected["spans"], result_id=selected["result_id"])
    return result_dict(row, include_content=False)


def model_job(db, job):
    from fde.access.service import authorize
    from fde.assets.service import get_version, lock_version_access, read_version_bytes
    from fde.identity.service import get_actor
    from fde.model_gateway.service import invoke
    from fde.processing.service import fence_result

    existing = db.scalar(select(ProcessingResult).where(ProcessingResult.job_id == job["id"]))
    if existing:
        return result_dict(existing, include_content=False)
    data = job["payload"]
    actor = get_actor(db, job["actor_id"])
    version = get_version(db, actor, data["version_id"])
    project_id = job["project_id"]
    authorize(db, actor, "project.read", project_id)
    if version["project_id"] and version["project_id"] != project_id:
        raise Problem(403, "model_project_mismatch", "The selected model policy does not match the asset's project.")
    from fde.ingestion.evidence import asr_spans, ocr_spans, validate_spans

    input_data = {"asset_version_id": version["id"], "filename": version["filename"], "content_type": version["media_type"]}
    purpose = data["purpose"]
    pages, evidence = [], []
    if purpose in {"asr", "ocr"}:
        if version["size"] > 50 * 1024**2:
            raise Problem(422, "model_input_limit", "Use a bounded media segment for model processing.")
        content = read_version_bytes(db, actor, version["id"])
        if purpose == "ocr" and version["media_type"] == "application/pdf":
            rendered = run_pdf_renderer(content, data.get("pages"))
            if rendered["status"] != "succeeded":
                fence_result(db)
                version = lock_version_access(db, actor, version["id"])
                row = _result(db, job, version, rendered)
                row.kind = "ocr"
                return result_dict(row, include_content=False)
            pages = rendered["pages"]
        elif purpose == "ocr":
            if version["media_type"] not in {"image/png", "image/jpeg", "image/webp"}:
                raise Problem(422, "ocr_format_unsupported", "OCR accepts PDF pages or PNG/JPEG/WebP images.")
            input_data["image_base64"] = base64.b64encode(content).decode("ascii")
        else:
            input_data["audio_bytes"] = content
    elif purpose == "embedding" and data.get("generation_id"):
        from fde.search.service import generation_source
        target = generation_source(db, actor, data["generation_id"], version["id"])
        input_data["text"] = target["text"]
    else:
        source = selected_evidence(db, actor, version["id"])
        if not source["spans"]:
            raise Problem(409, "parsed_source_required", "This model purpose requires parsed or adopted source evidence.")
        input_data["text"] = "\n".join(span["text"] for span in source["spans"])
    if pages:
        outputs, fixtures = [], []
        use_local = purpose == "ocr" and is_local_ocr_provider(data["provider"])
        for page in pages:
            page_no = page["page"]
            ckpt = _load_ocr_checkpoint(db, version["id"], data["provider"], data["model"], page_no)
            if ckpt is not None:
                evidence.extend(ckpt.spans)
                outputs.append({"page": page_no, "output": ckpt.output_json})
                fixtures.append(ckpt.is_fixture)
                continue
            if use_local:
                response = run_local_ocr(data["provider"], data["model"], page["png_base64"], page=page_no)
            else:
                page_input = {"asset_version_id": version["id"], "filename": version["filename"],
                              "content_type": "image/png", "page": page_no, "image_base64": page["png_base64"]}
                response = invoke(db, actor, project_id, purpose, data["provider"], data["model"], page_input)
            page_spans = ocr_spans(response.get("output"), page=page_no)
            page_output = response.get("output") or {}
            page_fixture = bool(response.get("is_fixture", False))
            _save_ocr_checkpoint(version["id"], data["provider"], data["model"], page_no,
                                 page_spans, page_output, page_fixture)
            evidence.extend(page_spans)
            outputs.append({"page": page_no, "output": page_output})
            fixtures.append(page_fixture)
        evidence = validate_spans(evidence)
        response = {"output": {"pages": outputs}, "is_fixture": any(fixtures)}
    else:
        if purpose == "ocr" and is_local_ocr_provider(data["provider"]):
            response = run_local_ocr(data["provider"], data["model"], input_data["image_base64"])
        else:
            response = invoke(db, actor, project_id, purpose, data["provider"], data["model"], input_data)
        if purpose == "ocr":
            evidence = ocr_spans(response.get("output"))
        elif purpose == "asr":
            evidence = asr_spans(response.get("output"))
    fence_result(db)
    version = lock_version_access(db, actor, version["id"])
    authorize(db, actor, "project.read", project_id)
    output = response.get("output", {})
    if len(json.dumps(output, ensure_ascii=False)) > 1000000:
        raise Problem(422, "model_output_limit", "Model output exceeded the processing limit.")
    row = ProcessingResult(version_id=version["id"], project_id=version["project_id"], owner_id=version["owner_id"],
                           audience=version["audience"], job_id=job["id"], kind=purpose, status="candidate",
                           processor_version=f"{data['provider']}:{data['model']}", provider=data["provider"], model=data["model"],
                           spans=evidence, warnings=[{"code": "human_review_required"}], output_json={"candidate": output},
                           is_fixture=response.get("is_fixture", False))
    if purpose == "embedding":
        from fde.search.service import index_embedding
        try:
            vector = output[0]["embedding"]
        except (TypeError, KeyError, IndexError):
            raise Problem(422, "embedding_invalid", "模型未返回约定的嵌入向量") from None
        row.index_version = index_embedding(db, actor, version["id"], data["provider"], data["model"], vector,
                                           generation_id=data.get("generation_id"),
                                           expected_hash=hashlib.sha256(input_data["text"].encode()).hexdigest())
        row.status = "succeeded"
    db.add(row)
    db.flush()
    return result_dict(row, include_content=False)


def selected_evidence(db, actor, version_id):
    from fde.assets.service import get_version

    get_version(db, actor, version_id)
    selection = db.scalar(select(EvidenceSelection).where(EvidenceSelection.version_id == version_id))
    row = db.get(ProcessingResult, selection.adopted_result_id) if selection else None
    if row is None or row.status != "accepted":
        row = db.scalar(select(ProcessingResult).where(ProcessingResult.version_id == version_id,
                        ProcessingResult.kind == "parse", ProcessingResult.status == "succeeded")
                        .order_by(ProcessingResult.created_at.desc(), ProcessingResult.id.desc()).limit(1))
    return {"result_id": row.id if row else None, "spans": row.spans if row else []}


def parsed_versions(db, actor, project_id):
    from fde.assets.service import list_project_version_metadata

    return [{"version_id": version["id"], **selected_evidence(db, actor, version["id"])}
            for version in list_project_version_metadata(db, actor, project_id)]


def get_text_spans(db, actor, version_id):
    selected = selected_evidence(db, actor, version_id)
    return [{"text": span["text"], "locator": {**span["location"], "processing_result_id": selected["result_id"]}}
            for span in selected["spans"]]


def adopt_result(ctx, result_id, note):
    from fde.assets.service import get_version, lock_version_access
    from fde.ingestion.evidence import validate_spans
    from fde.search.service import index_spans

    source = ctx.db.get(ProcessingResult, result_id)
    if source is None or source.status == "invalidated":
        raise Problem(404, "processing_result_not_found", "Processing result not found.")
    version = get_version(ctx.db, ctx.actor, source.version_id)
    if version["audience"] == "internal":
        ctx.require("project.edit", version["project_id"])
    else:
        ctx.require("private.edit", audience="private", owner_id=version["owner_id"], participants=version["participants"])
    lock_version_access(ctx.db, ctx.actor, source.version_id)
    ctx.version(source)
    if source.kind not in {"ocr", "asr", "correction", "parse"} or source.status not in {"candidate", "succeeded"}:
        raise Problem(409, "evidence_not_adoptable", "Only located parse, OCR, ASR or correction evidence can be adopted.")
    spans = validate_spans(source.spans)
    adopted = ctx.db.scalar(select(ProcessingResult).where(ProcessingResult.adoption_key == source.id))
    if adopted is None:
        adopted = ProcessingResult(version_id=source.version_id, project_id=source.project_id,
            owner_id=source.owner_id, audience=source.audience, kind="adopted", status="accepted",
            processor_version=source.processor_version, provider=source.provider, model=source.model,
            spans=spans, warnings=source.warnings, source_result_id=source.id, adoption_key=source.id,
            is_fixture=source.is_fixture, output_json={"adopted_by": ctx.actor.id, "note": note})
        ctx.db.add(adopted)
        ctx.db.flush()
    selection = ctx.db.scalar(select(EvidenceSelection).where(EvidenceSelection.version_id == source.version_id).with_for_update())
    if selection is None:
        ctx.db.add(EvidenceSelection(version_id=source.version_id, adopted_result_id=adopted.id))
    else:
        selection.adopted_result_id = adopted.id
        selection.revision += 1
    index_spans(ctx.db, ctx.actor, source.version_id, adopted.spans, result_id=adopted.id)
    ctx.audit("ingestion.evidence_adopted", source.project_id, adopted.id, {"candidate_id": source.id})
    return result_dict(adopted)


def create_correction(ctx, source, spans, text, note):
    from fde.ingestion.evidence import validate_spans

    if spans is None:
        if not text or len(source.spans) != 1:
            raise Problem(422, "correction_locations_required", "Multiple source spans require explicit preserved locations.")
        spans = [{"text": text, "location": source.spans[0]["location"]}]
    corrected = validate_spans(spans)
    known = {json.dumps(span["location"], sort_keys=True) for span in source.spans}
    if any(json.dumps(span["location"], sort_keys=True) not in known for span in corrected):
        raise Problem(422, "correction_location_changed", "Text corrections must preserve the source evidence locations.")
    row = ProcessingResult(version_id=source.version_id, project_id=source.project_id,
                           owner_id=source.owner_id, audience=source.audience, kind="correction",
                           status="candidate", processor_version="human-v1", spans=corrected, warnings=[],
                           output_json={"note": note, "editor_id": ctx.actor.id}, source_result_id=source.id)
    ctx.db.add(row)
    ctx.db.flush()
    ctx.audit("ingestion.correction_created", source.project_id, row.id)
    return result_dict(row)


def invalidate_versions(db, version_ids):
    from fde.search.service import invalidate_versions as invalidate_search

    invalidate_search(db, version_ids)
    if not version_ids:
        return
    for row in db.scalars(select(ProcessingResult).where(ProcessingResult.version_id.in_(version_ids)).with_for_update()):
        row.status, row.spans, row.output_json = "invalidated", [], {}
        row.warnings, row.error_code = [], "source_invalidated"
        row.revision += 1
    for row in db.scalars(select(DerivedArtifact).where(DerivedArtifact.version_id.in_(version_ids)).with_for_update()):
        row.state = "pending_delete"
        row.revision += 1


def cleanup_derived(db, version_ids):
    from fde.assets.service import delete_derived_blob

    rows = db.scalars(select(DerivedArtifact).where(DerivedArtifact.version_id.in_(version_ids),
                      DerivedArtifact.state == "pending_delete").with_for_update()).all()
    for row in rows:
        delete_derived_blob(db, row.storage_key)
        row.state = "deleted"
        row.revision += 1
    return len(rows)


def handle_job(db, job_dict):
    kind = job_dict["kind"]
    if kind == "assets.verify_upload":
        from fde.assets.service import verify_upload
        return verify_upload(db, job_dict)
    if kind == "assets.cleanup":
        from fde.assets.service import cleanup_asset
        return cleanup_asset(db, job_dict)
    if kind == "assets.cleanup_upload":
        from fde.assets.service import cleanup_upload
        return cleanup_upload(db, job_dict)
    if kind == "assets.expire_uploads":
        from fde.assets.service import expire_uploads
        return expire_uploads(db)
    if kind == "ingestion.parse":
        return parse_job(db, job_dict)
    if kind == "ingestion.model":
        return model_job(db, job_dict)
    if kind == "search.reindex":
        from fde.identity.service import get_actor
        from fde.search.service import reindex
        return reindex(db, get_actor(db, job_dict["actor_id"]), job_dict["payload"]["project_id"], job_dict["payload"]["index_version"],
                       config=job_dict["payload"].get("config"))
    if kind == "sync.prune":
        from fde.sync.service import prune_changes
        return prune_changes(db, job_dict["payload"]["project_id"])
    raise Problem(422, "job_kind_unsupported", "This worker does not support the requested job kind.")

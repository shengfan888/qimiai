import hashlib
import json

from sqlalchemy import select

from fde.access.service import authorize
from fde.core.errors import Problem
from fde.identity.service import get_actor
from fde.model_gateway.service import invoke
from fde.plugins.models import AgentRun

MANIFEST = {"id": "requirements.extract", "version": "1.0.0",
    "input_schema": {"version_ids": "array<asset_version_id>"},
    "output_schema": {"candidates": "array<{title,description,evidence}>"},
    "permissions": ["asset.read", "model.invoke"], "max_assets": 10,
    "max_input_chars": 100000, "max_candidates": 30, "timeout_seconds": 60,
    "writes_business_data": False}


def handle_job(db, job):
    from fde.assets.service import get_version
    from fde.ingestion.service import get_text_spans

    run = db.scalar(select(AgentRun).where(AgentRun.id == job["payload"]["run_id"]))
    if not run or run.state == "cancelled":
        raise Problem(409, "plugin_cancelled", "插件已取消")
    actor = get_actor(db, run.owner_id)
    authorize(db, actor, "project.edit", run.project_id)
    evidence, texts = [], []
    for version_id in run.version_ids:
        version = get_version(db, actor, version_id)
        if version["project_id"] != run.project_id:
            raise Problem(403, "plugin_input_scope", "插件输入必须属于指定项目")
        spans = get_text_spans(db, actor, version_id)
        for span in spans:
            texts.append(span["text"])
            evidence.append({"version_id": version_id, "locator": span["locator"]})
    text = "\n".join(texts)
    if not text:
        raise Problem(425, "plugin_input_not_ready", "资料解析尚未提供可用文本，稍后重试")
    if len(text) > MANIFEST["max_input_chars"]:
        raise Problem(422, "plugin_input_limit", "需要已解析、未超限的获准资料")
    result = invoke(db, actor, run.project_id, "requirements", run.provider, run.model,
                    {"text": text, "evidence": evidence})
    from pydantic import BaseModel, ConfigDict, Field

    class Candidate(BaseModel):
        model_config = ConfigDict(extra="forbid")
        title: str = Field(min_length=1, max_length=200)
        description: str = Field(max_length=10000)

    candidates = result["output"].get("candidates", [])
    if not isinstance(candidates, list) or len(candidates) > MANIFEST["max_candidates"]:
        raise Problem(422, "plugin_output_invalid", "模型候选结果不符合合同")
    validated = [{**Candidate.model_validate(item).model_dump(), "evidence": evidence}
                 for item in candidates]
    for version_id in run.version_ids:
        get_version(db, actor, version_id)
    from fde.processing.service import fence_result

    fence_result(db)
    run = db.scalar(select(AgentRun).where(AgentRun.id == run.id).with_for_update()
                    .execution_options(populate_existing=True))
    if run.state == "cancelled":
        raise Problem(409, "plugin_cancelled", "取消后结果不能生效")
    run.candidates, run.state = validated, "review_required"
    run.result_metadata = {**run.result_metadata,
        **{key: result.get(key) for key in ("provider", "model", "is_fixture", "usage", "invocation_id")},
        "input_sha256": hashlib.sha256(json.dumps({"text": text, "evidence": evidence},
            ensure_ascii=False, sort_keys=True).encode()).hexdigest()}
    run.revision += 1
    return {"run_id": run.id, "candidate_count": len(validated), "state": run.state}

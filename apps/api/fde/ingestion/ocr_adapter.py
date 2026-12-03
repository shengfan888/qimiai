"""Local/self-hosted OCR adapters for Baidu PaddleOCR (PP-OCRv5/PP-StructureV3/PaddleOCR-VL) and RapidOCR (ONNX)."""
import base64
import io
from functools import lru_cache

import httpx

from fde.core.config import settings
from fde.core.errors import Problem

LOCAL_OCR_PROVIDERS = frozenset({"rapidocr", "paddleocr", "paddleocr_http"})


def is_local_ocr_provider(provider: str | None) -> bool:
    return (provider or "").lower() in LOCAL_OCR_PROVIDERS


@lru_cache(maxsize=1)
def _rapidocr_engine():
    try:
        from rapidocr import RapidOCR  # type: ignore
        return ("rapidocr", RapidOCR())
    except ImportError:
        try:
            from rapidocr_onnxruntime import RapidOCR  # type: ignore
            return ("rapidocr_onnxruntime", RapidOCR())
        except ImportError as exc:
            raise Problem(
                503,
                "ocr_engine_not_installed",
                "本机未安装 RapidOCR（PP-OCRv5 ONNX 引擎）。请安装 `rapidocr` 或 `rapidocr-onnxruntime` 后重试。",
            ) from exc


@lru_cache(maxsize=1)
def _paddleocr_engine():
    try:
        from paddleocr import PaddleOCR  # type: ignore
        return PaddleOCR(use_angle_cls=True, lang="ch")
    except ImportError as exc:
        raise Problem(
            503,
            "ocr_engine_not_installed",
            "本机未安装 PaddleOCR。推荐轻量部署使用 `rapidocr`（ONNX），或配置内网 `FDE_OCR_PADDLE_ENDPOINT`。",
        ) from exc


def _to_list(value) -> list:
    if value is None:
        return []
    return list(value)


def _normalize_rapidocr_result(raw) -> dict:
    lines = []
    # Support both rapidocr v2/v3 object results and rapidocr_onnxruntime tuple (items, elapse)
    raw_txts = getattr(raw, "txts", None)
    if raw_txts is not None:
        txts = _to_list(raw_txts)
        scores = _to_list(getattr(raw, "scores", None))
        boxes = _to_list(getattr(raw, "boxes", None))
        for idx, text_val in enumerate(txts):
            cleaned = str(text_val).strip()
            if not cleaned:
                continue
            item = {"text": cleaned}
            if idx < len(scores):
                item["score"] = float(scores[idx])
            if idx < len(boxes):
                box = boxes[idx]
                item["box"] = box.tolist() if hasattr(box, "tolist") else box
            lines.append(item)
    else:
        items = raw[0] if isinstance(raw, tuple) else raw
        for entry in _to_list(items):
            if isinstance(entry, (list, tuple)) and len(entry) >= 2:
                box = entry[0]
                cleaned = str(entry[1]).strip()
                if not cleaned:
                    continue
                item = {"text": cleaned}
                if len(entry) >= 3 and entry[2] is not None:
                    item["score"] = float(entry[2])
                item["box"] = box.tolist() if hasattr(box, "tolist") else box
                lines.append(item)
    joined = "\n".join(line["text"] for line in lines)
    if not joined.strip():
        raise Problem(422, "ocr_empty_text", "OCR 未在该图片/页面中识别到有效文字")
    return {"text": joined, "lines": lines, "engine": "rapidocr-ppocr"}


def _normalize_paddleocr_result(raw) -> dict:
    lines = []
    for page_block in _to_list(raw):
        if isinstance(page_block, dict):
            # PaddleOCR 3.x dict output (rec_texts / rec_scores / rec_polys)
            texts = _to_list(page_block.get("rec_texts"))
            scores = _to_list(page_block.get("rec_scores"))
            raw_polys = page_block.get("rec_polys")
            if raw_polys is None:
                raw_polys = page_block.get("dt_polys")
            polys = _to_list(raw_polys)
            for idx, txt in enumerate(texts):
                cleaned = str(txt).strip()
                if not cleaned:
                    continue
                item = {"text": cleaned}
                if idx < len(scores):
                    item["score"] = float(scores[idx])
                if idx < len(polys):
                    poly = polys[idx]
                    item["box"] = poly.tolist() if hasattr(poly, "tolist") else poly
                lines.append(item)
        elif isinstance(page_block, list):
            # PaddleOCR 2.x list of [box, (text, score)]
            for entry in page_block:
                if isinstance(entry, (list, tuple)) and len(entry) >= 2:
                    box = entry[0]
                    info = entry[1]
                    txt = info[0] if isinstance(info, (list, tuple)) else info
                    score = info[1] if isinstance(info, (list, tuple)) and len(info) > 1 else None
                    cleaned = str(txt).strip()
                    if not cleaned:
                        continue
                    item = {"text": cleaned, "box": box.tolist() if hasattr(box, "tolist") else box}
                    if score is not None:
                        item["score"] = float(score)
                    lines.append(item)
    joined = "\n".join(line["text"] for line in lines)
    if not joined.strip():
        raise Problem(422, "ocr_empty_text", "PaddleOCR 未在该图片/页面中识别到有效文字")
    return {"text": joined, "lines": lines, "engine": "paddleocr"}


def run_local_ocr(provider: str, model: str, image_base64: str, *, page: int | None = None) -> dict:
    """Execute local RapidOCR / PaddleOCR or self-hosted PaddleOCR HTTP service on one image."""
    kind = provider.lower()
    image_bytes = base64.b64decode(image_base64)
    if kind == "rapidocr":
        _, engine = _rapidocr_engine()
        raw = engine(image_bytes)
        output = _normalize_rapidocr_result(raw)
        return {"output": output, "is_fixture": False}
    if kind == "paddleocr":
        engine = _paddleocr_engine()
        if hasattr(engine, "predict"):
            import tempfile
            with tempfile.NamedTemporaryFile(suffix=".png") as tmp:
                tmp.write(image_bytes)
                tmp.flush()
                raw = engine.predict(tmp.name)
        else:
            raw = engine.ocr(io.BytesIO(image_bytes), cls=True)
        output = _normalize_paddleocr_result(raw)
        return {"output": output, "is_fixture": False}
    if kind == "paddleocr_http":
        endpoint = (settings.ocr_paddle_endpoint or "").strip()
        if not endpoint:
            raise Problem(
                503,
                "ocr_endpoint_unconfigured",
                "未配置内网 PaddleOCR 服务地址（请设置环境变量 FDE_OCR_PADDLE_ENDPOINT）。",
            )
        try:
            with httpx.Client(timeout=settings.ocr_timeout_seconds) as client:
                resp = client.post(
                    endpoint,
                    json={"image_base64": image_base64, "model": model, "page": page},
                )
            if resp.status_code >= 400:
                raise Problem(502, "ocr_upstream_error", f"内网 PaddleOCR 服务返回 HTTP {resp.status_code}")
            payload = resp.json()
        except Problem:
            raise
        except Exception as exc:
            raise Problem(502, "ocr_upstream_unavailable", f"内网 PaddleOCR 服务不可达：{exc}") from exc
        if isinstance(payload, dict) and isinstance(payload.get("text"), str) and payload["text"].strip():
            return {"output": payload, "is_fixture": False}
        if isinstance(payload, dict) and isinstance(payload.get("result"), dict):
            return {"output": _normalize_paddleocr_result([payload["result"]]), "is_fixture": False}
        raise Problem(422, "ocr_output_invalid", "内网 PaddleOCR 返回格式缺少有效 text 字段")
    raise Problem(422, "ocr_provider_unsupported", f"不支持的本地 OCR 提供方：{provider}")

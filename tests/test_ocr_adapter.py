"""Unit tests for PaddleOCR / RapidOCR normalization and local provider routing."""
import base64
from types import SimpleNamespace

import pytest
from fde.core.errors import Problem
from fde.ingestion.ocr_adapter import (
    _normalize_paddleocr_result,
    _normalize_rapidocr_result,
    is_local_ocr_provider,
    run_local_ocr,
)


def test_local_ocr_provider_detection():
    assert is_local_ocr_provider("rapidocr")
    assert is_local_ocr_provider("paddleocr")
    assert is_local_ocr_provider("paddleocr_http")
    assert not is_local_ocr_provider("openai")


def test_normalize_rapidocr_v2_and_v3_outputs():
    class FakeArray:
        def __init__(self, items):
            self._items = items

        def __bool__(self):
            raise ValueError("The truth value of an array with more than one element is ambiguous")

        def __iter__(self):
            return iter(self._items)

        def tolist(self):
            return self._items

    v3 = SimpleNamespace(
        txts=("合同甲方：星辰零售", "交付日期：2026-12-30"),
        scores=FakeArray([0.98, 0.96]),
        boxes=FakeArray([FakeArray([[0, 0]]), FakeArray([[0, 10]])]),
    )
    out3 = _normalize_rapidocr_result(v3)
    assert "合同甲方：星辰零售" in out3["text"]
    assert len(out3["lines"]) == 2
    assert out3["lines"][0]["score"] == 0.98
    assert out3["lines"][0]["box"] == [[0, 0]]

    v2 = ([[[[0, 0], [10, 0], [10, 10], [0, 10]], "条款一：数据不出内网", 0.99]], [0.12])
    out2 = _normalize_rapidocr_result(v2)
    assert out2["text"] == "条款一：数据不出内网"


def test_normalize_paddleocr_v2_and_v3_outputs():
    v3 = [{"rec_texts": ["第一页标题", "核心约束"], "rec_scores": [0.99, 0.95], "rec_polys": [[[1, 2]], [[3, 4]]]}]
    out3 = _normalize_paddleocr_result(v3)
    assert out3["text"] == "第一页标题\n核心约束"
    assert len(out3["lines"]) == 2

    v2 = [[[[[0, 0]], ("预算审批单", 0.97)]]]
    out2 = _normalize_paddleocr_result(v2)
    assert out2["text"] == "预算审批单"


def test_paddleocr_http_requires_endpoint():
    img_b64 = base64.b64encode(b"fake-png").decode("ascii")
    with pytest.raises(Problem) as exc:
        run_local_ocr("paddleocr_http", "pp-ocrv5", img_b64)
    assert exc.value.code == "ocr_endpoint_unconfigured"

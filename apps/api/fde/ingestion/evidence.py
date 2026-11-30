"""Validated candidate evidence. Provider text is never adopted automatically."""
import math
from typing import Literal

from pydantic import Field, model_validator

from fde.core.api import Schema
from fde.core.errors import Problem


class Locator(Schema):
    kind: Literal["text", "page", "paragraph", "table_cell", "cell", "slide_text", "slide_table_cell", "time", "image", "file"]
    part: str | None = Field(default=None, max_length=500)
    page: int | None = Field(default=None, ge=1, le=10000)
    line: int | None = Field(default=None, ge=1)
    character_start: int | None = Field(default=None, ge=0)
    character_end: int | None = Field(default=None, ge=0)
    paragraph: int | None = Field(default=None, ge=1)
    table: int | None = Field(default=None, ge=1)
    row: int | None = Field(default=None, ge=1)
    column: int | None = Field(default=None, ge=1)
    column_span: int | None = Field(default=None, ge=1)
    cell_paragraph: int | None = Field(default=None, ge=1)
    sheet: str | None = Field(default=None, max_length=255)
    cell: str | None = Field(default=None, pattern=r"^[A-Z]+[1-9][0-9]*$")
    value_type: str | None = Field(default=None, max_length=20)
    cached_formula_result: bool | None = None
    slide: int | None = Field(default=None, ge=1)
    shape_id: str | None = Field(default=None, max_length=100)
    start_ms: int | None = Field(default=None, ge=0, le=9223372036854)
    end_ms: int | None = Field(default=None, ge=1, le=9223372036854)

    @model_validator(mode="after")
    def coordinates(self):
        required = {"page": ("page",), "paragraph": ("paragraph",), "text": ("line",),
                    "table_cell": ("table", "row", "column"), "cell": ("sheet", "cell"),
                    "slide_text": ("slide", "paragraph"), "slide_table_cell": ("slide", "table", "row", "column"),
                    "time": ("start_ms", "end_ms")}
        if any(getattr(self, key) is None for key in required.get(self.kind, ())):
            raise ValueError("Evidence location is missing required source coordinates")
        if self.kind == "time" and self.end_ms <= self.start_ms:
            raise ValueError("Evidence end time must exceed its start")
        return self


class EvidenceSpan(Schema):
    text: str = Field(min_length=1, max_length=1000000)
    location: Locator


def validate_spans(spans):
    if not isinstance(spans, list) or not 1 <= len(spans) <= 10000:
        raise Problem(422, "evidence_spans_invalid", "Evidence requires 1..10000 located text spans.")
    result = [EvidenceSpan.model_validate(span).model_dump(exclude_none=True) for span in spans]
    if sum(len(span["text"]) for span in result) > 1000000:
        raise Problem(422, "evidence_text_limit", "Evidence exceeds the text limit.")
    return result


def ocr_spans(output, *, page=None):
    # The worker binds the page to the rendered source; providers cannot invent page identity.
    if not isinstance(output, dict):
        raise Problem(422, "ocr_output_invalid", "OCR must return an object containing text.")
    text = output.get("text")
    if not isinstance(text, str) or not text.strip():
        raise Problem(422, "ocr_output_invalid", "OCR must return nonempty text for this image.")
    return validate_spans([{"text": text, "location": {"kind": "page", "page": page} if page else {"kind": "image"}}])


def asr_spans(output):
    if not isinstance(output, dict) or not isinstance(output.get("segments"), list):
        raise Problem(422, "asr_timestamps_required", "ASR must return timestamped segments.")
    if not 1 <= len(output["segments"]) <= 10000:
        raise Problem(422, "asr_segment_limit", "ASR requires 1..10000 timestamped segments.")
    spans = []
    last_start = -1
    duration = output.get("duration")
    if duration is not None and (not isinstance(duration, (int, float)) or isinstance(duration, bool)
                                 or not math.isfinite(duration) or duration <= 0):
        raise Problem(422, "asr_time_invalid", "ASR duration is invalid.")
    for segment in output["segments"]:
        if not isinstance(segment, dict):
            raise Problem(422, "asr_segment_invalid", "ASR segments must be objects.")
        start, end = segment.get("start"), segment.get("end")
        if (not isinstance(start, (float, int)) or not isinstance(end, (float, int))
                or isinstance(start, bool) or isinstance(end, bool)
                or not math.isfinite(start) or not math.isfinite(end) or start < last_start
                or start < 0 or end <= start or (isinstance(duration, (int, float)) and end > duration + 0.01)):
            raise Problem(422, "asr_time_invalid", "ASR segment timestamps are invalid or out of source bounds.")
        spans.append({"text": segment.get("text"), "location": {
            "kind": "time", "start_ms": round(start * 1000), "end_ms": round(end * 1000)}})
        last_start = start
    return validate_spans(spans)

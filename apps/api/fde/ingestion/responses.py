from datetime import datetime

from pydantic import Field

from fde.core.responses import EvidenceSpanOutput, JsonValue, Output, Page


class ProcessingWarningOutput(Output):
    code: str
    page: int | None = None
    detail: str | None = None


class ProcessingResultOutput(Output):
    id: str
    revision: int
    version_id: str
    kind: str
    status: str
    processor_version: str
    provider: str | None
    model: str | None
    warnings: list[ProcessingWarningOutput]
    isolation: str | None
    error_code: str | None
    index_version: str | None
    source_result_id: str | None
    is_fixture: bool
    created_at: datetime
    spans: list[EvidenceSpanOutput]
    output: JsonValue = Field(json_schema_extra={"x-json-extension": True, "x-max-encoded-bytes": 1_000_000})


class ProcessingResultPageOutput(Page[ProcessingResultOutput]):
    selected_result_id: str | None

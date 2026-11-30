from datetime import datetime
from typing import Literal

from fde.core.responses import EvidenceSpanOutput, Output

MaterialKind = Literal["note", "link", "file", "audio", "video", "capture"]


class MaterialOutput(Output):
    id: str
    source: Literal["inbox", "asset"]
    source_id: str
    revision: int
    title: str
    kind: MaterialKind
    owner_id: str
    project_ids: list[str]
    visibility: Literal["private", "team"]
    state: str
    created_at: datetime
    asset_version_id: str | None
    capture_session_id: str | None
    media_type: str | None
    size: int | None
    collection_group_id: str | None


class MaterialDetailOutput(MaterialOutput):
    text: str | None
    source_reference: str | None
    download_path: str | None
    processing_path: str | None
    capture_path: str | None
    editable: bool
    # Customer exposure still requires the existing frozen release workflow.
    customer_publication: Literal["requires_release"]


class MaterialEvidenceOutput(Output):
    material_id: str
    asset_version_id: str
    result_id: str | None
    spans: list[EvidenceSpanOutput]
    next_offset: int | None

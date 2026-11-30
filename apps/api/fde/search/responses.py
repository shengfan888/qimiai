from fde.core.responses import EvidenceLocator, Output


class SearchHitOutput(Output):
    id: str
    version_id: str
    asset_id: str
    project_id: str | None
    filename: str
    snippet: str
    location: EvidenceLocator
    score: float
    index_version: str


class SemanticHitOutput(Output):
    id: str
    version_id: str
    asset_id: str
    filename: str
    snippet: str
    location: EvidenceLocator
    distance: float
    index_version: str


class EmbeddingContractOutput(Output):
    provider: str
    model: str
    dimensions: int


class IndexConfigOutput(Output):
    tokenizer: str | None = None
    embeddings: list[EmbeddingContractOutput] | None = None


class SearchIndexOutput(Output):
    id: str
    name: str
    state: str
    revision: int
    config: IndexConfigOutput
    versions_indexed: int


class SearchIndexListOutput(SearchIndexOutput):
    tokenizer: str

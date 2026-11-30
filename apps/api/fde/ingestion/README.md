# Isolated processing

Build the dedicated parser image from this directory:

```sh
docker build -t fde-parser:local -f apps/api/fde/ingestion/Dockerfile .
```

The production worker must have access to a dedicated container runtime. `parser_mode=docker`
runs each parser with network disabled, read-only root and input mounts, a non-root UID, no
capabilities, no-new-privileges, 256 MiB memory, one CPU, 32 processes and a bounded tmpfs. A
timeout removes the named parser container, not just its Docker client. The ordinary API container
does not need or receive a Docker socket. A worker without this runtime returns an explicit
`isolated_parser_container_unavailable` result. There is no automatic weaker fallback.

`parser_mode=subprocess` is development/test only. Its output explicitly states
`development_subprocess_not_network_isolated`; it is not evidence of production isolation.
Production settings reject this mode. Original source bytes remain unchanged on any parser failure.

The deterministic parser handles TXT, PDF, DOCX, XLSX and PPTX. It bounds input, archive expansion,
entry count, extracted text, page count and process duration. XML uses defusedxml. It never invokes
Office, evaluates formulas, resolves package external links, runs macros or extracts archive entries
to arbitrary paths. Locations are source coordinates: TXT character/line offsets, real PDF pages,
DOCX XML paragraphs and table cells, XLSX worksheet/cell addresses, PPTX ordered slides and shapes.
Limitations such as headers/footers, slide images and cached spreadsheet formula values are visible
warnings. Empty scanned pages request OCR rather than inventing text.

OCR, ASR, classification, summaries and embeddings go only through `model_gateway.invoke`.
ASR passes bounded `audio_bytes` plus filename/content_type; OCR passes image_base64. Other
purposes require successfully parsed text. Jobs store version IDs and provider/model metadata;
they do not store model-input audio/base64 in their payloads. Private media requires an explicitly
selected project policy and access to that project. Provider outputs remain candidates; they do
not write requirements, confirmations or other business facts. Human corrections create a new
candidate result referencing the prior result. Fixture outputs retain `is_fixture=true`.

`POST /v1/ingestion/results/{id}/adopt` (If-Match of the candidate plus a review note)
creates a separate immutable adopted result and updates the source's evidence selection. Repeating
adoption of the same candidate selects the same adopted result. Corrections preserve source
coordinates; multi-span corrections supply explicit `spans`, while single-span corrections may
use `text`. Native re-parsing never replaces a human-selected result. `get_text_spans` and index
builds consume the selected evidence and include its processing-result identity in plugin locators.

OCR returns `{"text":"..."}` for each bounded image. PDF OCR first renders explicitly selected
1-based pages in the same no-network sandbox using pypdfium2 5.15.2 (at most 20 pages and 16 MiB
PNG output); rendered PNGs are transient, not unregistered persisted preview objects. ASR uses
timestamped `segments` with finite increasing `start`/`end` seconds and bounded duration. These
schemas are verified independently of real model quality. No provider is invoked automatically
merely because the parser reported `ocr_required`.

Derived results recheck source access before writing and preserve their processor/model version.
Deleting a source clears text/model payloads, full-text entries and vectors in the same transaction,
then removes registered derivative objects through the cleanup job.

Search uses jieba 0.42.1 search tokens with PostgreSQL `simple` TSVECTOR and pg_trgm titles.
An explicitly materialized authorized relation is ranked and limited; the same query checks live
asset/version availability, so a stale index cannot expose a deleted source. Index generations
are built with a fixed source manifest and explicit embedding contracts. Ready and retired
candidates are not rebuilt during activation or rollback. Rebuilding the same configuration may
copy only vectors whose source text hash, provider, model and dimensions match. Missing vectors
leave a candidate `awaiting_embeddings`; explicit embedding jobs can target its `generation_id`.
Building or activating an index never invokes a provider. No unconfigured embedding or semantic
search result is manufactured.

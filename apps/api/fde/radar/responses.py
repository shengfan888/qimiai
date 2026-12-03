from datetime import datetime
from typing import Literal

from fde.core.responses import Output

MediaKind = Literal["article", "podcast", "video"]
HealthState = Literal["healthy", "degraded", "dead"]
SubscriptionScope = Literal["personal", "project"]


class RadarCategoryOutput(Output):
    id: str
    name: str
    icon: str
    description: str
    feed_count: int


class RadarBundleOutput(Output):
    id: str
    name: str
    description: str
    categories: list[str]
    feed_count: int


class RadarCatalogFeedOutput(Output):
    key: str
    title: str
    url: str
    site_url: str | None
    category: str
    language: str
    media_kind: MediaKind
    is_top200: bool
    description: str
    subscribed: bool


class RadarCatalogOutput(Output):
    categories: list[RadarCategoryOutput]
    bundles: list[RadarBundleOutput]
    feeds: list[RadarCatalogFeedOutput]


class FeedSourceOutput(Output):
    id: str
    url: str
    site_url: str | None
    title: str
    description: str
    category: str
    language: str
    media_kind: MediaKind
    is_top200: bool
    catalog_key: str | None
    health_state: HealthState
    consecutive_failures: int
    last_fetched_at: datetime | None
    last_error: str | None


class FeedSubscriptionOutput(Output):
    id: str
    revision: int
    scope: SubscriptionScope
    project_id: str | None
    custom_title: str | None
    enabled: bool
    keywords: list[str]
    source: FeedSourceOutput
    created_at: datetime


class RadarEntryOutput(Output):
    id: str
    source_id: str
    source_title: str
    category: str
    language: str
    media_kind: MediaKind
    url: str
    title: str
    author: str | None
    summary: str
    ai_summary: str | None
    audio_url: str | None
    published_at: datetime
    read: bool
    starred: bool
    clipped_material_id: str | None
    matched_project_id: str | None


class RadarEntryDetailOutput(RadarEntryOutput):
    content_markdown: str
    bilingual_markdown: str | None


class RadarClusterOutput(Output):
    id: str
    revision: int
    project_id: str | None
    title: str
    why_it_matters: str
    key_facts: list[str]
    entry_ids: list[str]
    entry_count: int
    category: str
    window_hours: int
    dismissed: bool
    created_at: datetime


class RadarRefreshOutput(Output):
    checked_sources: int
    updated_sources: int
    new_entries: int
    failed_sources: int


class RadarOpmlImportOutput(Output):
    imported_count: int
    skipped_count: int
    subscriptions: list[FeedSubscriptionOutput]


class RadarClipOutput(Output):
    entry_id: str
    material_id: str
    project_id: str | None
    title: str

from typing import Annotated, Literal
from uuid import UUID

from fastapi import Depends, Query
from pydantic import Field

from fde.core.api import Context, Router, Schema, get_context, permission
from fde.core.responses import Items, Page
from fde.radar import service
from fde.radar.responses import (
    FeedSubscriptionOutput,
    MediaKind,
    RadarCatalogOutput,
    RadarClipOutput,
    RadarClusterOutput,
    RadarEntryDetailOutput,
    RadarEntryOutput,
    RadarOpmlImportOutput,
    RadarRefreshOutput,
    SubscriptionScope,
)

router = Router(tags=["radar"])
Ctx = Annotated[Context, Depends(get_context)]


class RadarSubscribeInput(Schema):
    scope: SubscriptionScope = "personal"
    project_id: UUID | None = None
    catalog_key: str | None = Field(default=None, max_length=120)
    bundle_id: str | None = Field(default=None, max_length=60)
    category: str | None = Field(default=None, max_length=60)
    url: str | None = Field(default=None, max_length=2048)
    title: str | None = Field(default=None, max_length=300)
    keywords: list[str] = Field(default_factory=list, max_length=20)


class RadarOpmlInput(Schema):
    opml_xml: str = Field(min_length=20, max_length=1_500_000)
    scope: SubscriptionScope = "personal"
    project_id: UUID | None = None


class RadarRefreshInput(Schema):
    source_id: UUID | None = None
    force: bool = False


class RadarClusterGenerateInput(Schema):
    project_id: UUID | None = None
    window_hours: int = Field(default=48, ge=1, le=168)


class RadarEntryStateInput(Schema):
    read: bool | None = None
    starred: bool | None = None


class RadarEntryAssistInput(Schema):
    mode: Literal["summary", "bilingual"] = "summary"


class RadarClipInput(Schema):
    project_id: UUID | None = None
    title: str | None = Field(default=None, min_length=1, max_length=255)
    excerpt: str | None = Field(default=None, max_length=20_000)


@router.get("/v1/radar/catalog", response_model=RadarCatalogOutput,
            openapi_extra=permission("private.read", "radar"))
def catalog(ctx: Ctx, category: str | None = None, q: str | None = Query(default=None, max_length=100),
            top200_only: bool = False):
    return service.get_catalog(ctx, category=category, q=q, top200_only=top200_only)


@router.get("/v1/radar/subscriptions", response_model=Items[FeedSubscriptionOutput],
            openapi_extra=permission("private.read", "radar"))
def subscriptions(ctx: Ctx, project_id: UUID | None = None):
    return {"items": service.list_subscriptions(ctx, project_id=str(project_id) if project_id else None)}


@router.post("/v1/radar/subscriptions", response_model=Items[FeedSubscriptionOutput],
             openapi_extra=permission("private.edit", "radar"))
def subscribe(data: RadarSubscribeInput, ctx: Ctx):
    items = service.subscribe(
        ctx,
        scope=data.scope,
        project_id=str(data.project_id) if data.project_id else None,
        catalog_key=data.catalog_key,
        bundle_id=data.bundle_id,
        category=data.category,
        url=data.url,
        title=data.title,
        keywords=data.keywords,
    )
    return {"items": items}


@router.post("/v1/radar/subscriptions/opml", response_model=RadarOpmlImportOutput,
             openapi_extra=permission("private.edit", "radar"))
def import_opml(data: RadarOpmlInput, ctx: Ctx):
    return service.import_opml(
        ctx, data.opml_xml, scope=data.scope, project_id=str(data.project_id) if data.project_id else None
    )


@router.delete("/v1/radar/subscriptions/{subscription_id}", response_model=FeedSubscriptionOutput,
               openapi_extra=permission("private.edit", "radar"))
def unsubscribe(subscription_id: UUID, ctx: Ctx):
    return service.unsubscribe(ctx, str(subscription_id))


@router.post("/v1/radar/refresh", response_model=RadarRefreshOutput,
             openapi_extra=permission("private.edit", "radar"))
def refresh(data: RadarRefreshInput, ctx: Ctx):
    return service.refresh_sources(ctx, source_id=str(data.source_id) if data.source_id else None, force=data.force)


@router.get("/v1/radar/clusters", response_model=Items[RadarClusterOutput],
            openapi_extra=permission("private.read", "radar"))
def clusters(ctx: Ctx, project_id: UUID | None = None, limit: int = Query(12, ge=1, le=50)):
    return {"items": service.list_clusters(ctx, project_id=str(project_id) if project_id else None, limit=limit)}


@router.post("/v1/radar/clusters/generate", response_model=Items[RadarClusterOutput],
             openapi_extra=permission("private.edit", "radar"))
def generate_clusters(data: RadarClusterGenerateInput, ctx: Ctx):
    return {"items": service.generate_clusters(
        ctx, project_id=str(data.project_id) if data.project_id else None, window_hours=data.window_hours
    )}


@router.get("/v1/radar/entries", response_model=Page[RadarEntryOutput],
            openapi_extra=permission("private.read", "radar"))
def entries(ctx: Ctx, category: str | None = None, project_id: UUID | None = None,
            source_id: UUID | None = None, media_kind: MediaKind | None = None,
            unread_only: bool = False, starred_only: bool = False, include_noise: bool = False,
            q: str | None = Query(default=None, max_length=200),
            after: str | None = None, limit: int = Query(40, ge=1, le=100)):
    return service.list_entries(
        ctx,
        category=category,
        project_id=str(project_id) if project_id else None,
        source_id=str(source_id) if source_id else None,
        media_kind=media_kind,
        unread_only=unread_only,
        starred_only=starred_only,
        include_noise=include_noise,
        q=q,
        limit=limit,
        after=after,
    )


@router.get("/v1/radar/entries/{entry_id}", response_model=RadarEntryDetailOutput,
            openapi_extra=permission("private.read", "radar"))
def entry(entry_id: UUID, ctx: Ctx):
    return service.get_entry(ctx, str(entry_id))


@router.patch("/v1/radar/entries/{entry_id}", response_model=RadarEntryDetailOutput,
              openapi_extra=permission("private.edit", "radar"))
def update_entry(entry_id: UUID, data: RadarEntryStateInput, ctx: Ctx):
    return service.update_entry_state(ctx, str(entry_id), read=data.read, starred=data.starred)


@router.post("/v1/radar/entries/{entry_id}/assist", response_model=RadarEntryDetailOutput,
             openapi_extra=permission("private.edit", "radar"))
def assist(entry_id: UUID, data: RadarEntryAssistInput, ctx: Ctx):
    return service.assist_entry(ctx, str(entry_id), mode=data.mode)


@router.post("/v1/radar/entries/{entry_id}/clip", response_model=RadarClipOutput,
             openapi_extra=permission("private.edit", "radar"))
def clip(entry_id: UUID, data: RadarClipInput, ctx: Ctx):
    return service.clip_entry_to_material(
        ctx,
        str(entry_id),
        project_id=str(data.project_id) if data.project_id else None,
        excerpt=data.excerpt,
        title=data.title,
    )

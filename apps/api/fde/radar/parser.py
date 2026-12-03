"""Safe RSS/Atom/JSON Feed + OPML parsing, SSRF guard, HTML sanitization, and noise filtering."""
import hashlib
import html
import json
import re
from datetime import UTC, datetime
from email.utils import parsedate_to_datetime
from ipaddress import ip_address
from urllib.parse import urlparse

from defusedxml import ElementTree as ET

from fde.core.errors import Problem

NOISE_PATTERNS = (
    re.compile(r"\b(hiring|we'?re hiring|job opening|sponsored|advertisement|promo code|giveaway)\b", re.I),
    re.compile(r"(招聘|诚聘|广告推广|限时优惠|福利抽奖)"),
)


def validate_public_url(raw_url: str) -> str:
    """Block SSRF targets: require public http(s) host, no credentials, no private/loopback IPs."""
    url = raw_url.strip()
    parsed = urlparse(url)
    host = (parsed.hostname or "").lower().rstrip(".")
    if parsed.scheme not in {"http", "https"} or not host:
        raise Problem(422, "invalid_feed_url", "订阅地址必须是有效的 HTTP/HTTPS 公开网址")
    if parsed.username or parsed.password:
        raise Problem(422, "invalid_feed_url", "订阅地址不能包含账号密码")
    if "." not in host or host in {"localhost"} or host.endswith((".localhost", ".local", ".internal", ".lan")):
        raise Problem(422, "ssrf_blocked", "禁止订阅本机或内网地址")
    try:
        addr = ip_address(host.strip("[]"))
    except ValueError:
        pass
    else:
        if not addr.is_global:
            raise Problem(422, "ssrf_blocked", "禁止订阅私有或回环 IP 地址")
    return url


def html_to_markdown(raw: str, *, max_chars: int = 80_000) -> str:
    """Convert feed HTML snippets to clean readable Markdown without executing scripts."""
    if not raw:
        return ""
    text = re.sub(r"(?is)<(script|style|noscript|iframe|object)[^>]*>.*?</\1>", "", raw)
    text = re.sub(r"(?i)<br\s*/?>", "\n", text)
    text = re.sub(r"(?i)</(p|div|li|h[1-6]|blockquote|tr)>", "\n\n", text)
    text = re.sub(r"(?i)<li[^>]*>", "- ", text)
    text = re.sub(r"(?i)<h([1-3])[^>]*>", lambda m: "#" * int(m.group(1)) + " ", text)
    text = re.sub(r"(?is)<a[^>]+href=[\"']([^\"']+)[\"'][^>]*>(.*?)</a>", r"[\2](\1)", text)
    text = re.sub(r"(?is)<[^>]+>", "", text)
    text = html.unescape(text)
    text = re.sub(r"\r\n?", "\n", text)
    text = re.sub(r"\n{3,}", "\n\n", text)
    return text.strip()[:max_chars]


def _parse_date(value: str | None) -> datetime:
    if not value:
        return datetime.now(UTC)
    text = value.strip()
    try:
        dt = datetime.fromisoformat(text.replace("Z", "+00:00"))
        return dt if dt.tzinfo else dt.replace(tzinfo=UTC)
    except ValueError:
        pass
    try:
        dt = parsedate_to_datetime(text)
        return dt if dt.tzinfo else dt.replace(tzinfo=UTC)
    except Exception:
        return datetime.now(UTC)


def _strip_ns(tag: str) -> str:
    return tag.rsplit("}", 1)[-1].lower()


def _child_text(elem, *names: str) -> str:
    wanted = set(names)
    for child in elem:
        if _strip_ns(child.tag) in wanted and child.text:
            return child.text.strip()
    return ""


def is_noise(title: str, summary: str) -> bool:
    combined = f"{title}\n{summary[:400]}"
    return any(pattern.search(combined) for pattern in NOISE_PATTERNS)


def parse_feed(raw_bytes: bytes, source_url: str, *, max_items: int = 40) -> dict:
    """Parse RSS 2.0, Atom 1.0, or JSON Feed 1.1 into normalized source metadata and entries."""
    raw_text = raw_bytes.decode("utf-8", errors="replace").strip()
    if raw_text.startswith("{"):
        return _parse_json_feed(raw_text, source_url, max_items=max_items)
    try:
        root = ET.fromstring(raw_bytes)
    except Exception as exc:
        raise Problem(422, "invalid_feed_xml", f"无法解析订阅源 XML：{exc}") from None

    root_tag = _strip_ns(root.tag)
    if root_tag == "feed":
        return _parse_atom(root, source_url, max_items=max_items)
    channel = None
    for child in root:
        if _strip_ns(child.tag) == "channel":
            channel = child
            break
    if channel is None:
        channel = root
    return _parse_rss(channel, source_url, max_items=max_items)


def _parse_json_feed(raw_text: str, source_url: str, *, max_items: int) -> dict:
    try:
        data = json.loads(raw_text)
    except ValueError:
        raise Problem(422, "invalid_feed_json", "无法解析 JSON Feed") from None
    items = []
    for entry in (data.get("items") or [])[:max_items]:
        if not isinstance(entry, dict):
            continue
        url = str(entry.get("url") or entry.get("external_url") or source_url)[:2048]
        title = str(entry.get("title") or url)[:500]
        body = entry.get("content_text") or html_to_markdown(str(entry.get("content_html") or ""))
        summary = html_to_markdown(str(entry.get("summary") or body))[:600]
        ext_id = str(entry.get("id") or hashlib.sha256(url.encode()).hexdigest())[:255]
        author = None
        authors = entry.get("authors") or []
        if authors and isinstance(authors[0], dict):
            author = str(authors[0].get("name") or "")[:200] or None
        audio_url = None
        for att in entry.get("attachments") or []:
            if isinstance(att, dict) and str(att.get("mime_type", "")).startswith("audio/"):
                audio_url = str(att.get("url") or "")[:2048] or None
                break
        items.append({
            "external_id": ext_id,
            "url": url,
            "title": title,
            "author": author,
            "summary": summary,
            "content_markdown": body[:80_000] or summary,
            "audio_url": audio_url,
            "published_at": _parse_date(entry.get("date_published") or entry.get("date_modified")),
            "noise_filtered": is_noise(title, summary),
        })
    return {
        "title": str(data.get("title") or source_url)[:300],
        "site_url": str(data.get("home_page_url") or "")[:2048] or None,
        "description": str(data.get("description") or "")[:2000],
        "items": items,
    }


def _parse_atom(root, source_url: str, *, max_items: int) -> dict:
    title = _child_text(root, "title") or source_url
    description = _child_text(root, "subtitle", "tagline")
    site_url = None
    for child in root:
        if _strip_ns(child.tag) == "link" and child.attrib.get("rel", "alternate") == "alternate":
            site_url = child.attrib.get("href")
            break
    items = []
    for entry in [c for c in root if _strip_ns(c.tag) == "entry"][:max_items]:
        entry_title = html.unescape(_child_text(entry, "title") or "未命名条目")[:500]
        link = source_url
        audio_url = None
        for child in entry:
            if _strip_ns(child.tag) == "link":
                rel = child.attrib.get("rel", "alternate")
                href = child.attrib.get("href", "")
                if rel == "alternate" and href:
                    link = href
                elif rel == "enclosure" and child.attrib.get("type", "").startswith("audio/") and href:
                    audio_url = href[:2048]
        raw_content = _child_text(entry, "content") or _child_text(entry, "summary")
        md = html_to_markdown(raw_content)
        summary = html_to_markdown(_child_text(entry, "summary") or raw_content)[:600]
        author = None
        for child in entry:
            if _strip_ns(child.tag) == "author":
                author = _child_text(child, "name")[:200] or None
                break
        ext_id = (_child_text(entry, "id") or hashlib.sha256(link.encode()).hexdigest())[:255]
        published = _parse_date(_child_text(entry, "published", "updated"))
        items.append({
            "external_id": ext_id,
            "url": link[:2048],
            "title": entry_title,
            "author": author,
            "summary": summary,
            "content_markdown": md or summary,
            "audio_url": audio_url,
            "published_at": published,
            "noise_filtered": is_noise(entry_title, summary),
        })
    return {"title": title[:300], "site_url": site_url[:2048] if site_url else None,
            "description": description[:2000], "items": items}


def _parse_rss(channel, source_url: str, *, max_items: int) -> dict:
    title = _child_text(channel, "title") or source_url
    site_url = _child_text(channel, "link") or None
    description = html_to_markdown(_child_text(channel, "description"))[:2000]
    items = []
    for item in [c for c in channel if _strip_ns(c.tag) == "item"][:max_items]:
        entry_title = html.unescape(_child_text(item, "title") or "未命名条目")[:500]
        link = (_child_text(item, "link") or source_url)[:2048]
        raw_content = _child_text(item, "encoded", "content", "description")
        md = html_to_markdown(raw_content)
        summary = html_to_markdown(_child_text(item, "description") or raw_content)[:600]
        author = (_child_text(item, "creator", "author") or "")[:200] or None
        audio_url = None
        for child in item:
            if _strip_ns(child.tag) == "enclosure":
                mime = child.attrib.get("type", "")
                if mime.startswith("audio/") and child.attrib.get("url"):
                    audio_url = child.attrib["url"][:2048]
                    break
        guid = (_child_text(item, "guid") or hashlib.sha256(link.encode()).hexdigest())[:255]
        published = _parse_date(_child_text(item, "pubdate", "date", "updated"))
        items.append({
            "external_id": guid,
            "url": link,
            "title": entry_title,
            "author": author,
            "summary": summary,
            "content_markdown": md or summary,
            "audio_url": audio_url,
            "published_at": published,
            "noise_filtered": is_noise(entry_title, summary),
        })
    return {"title": title[:300], "site_url": site_url[:2048] if site_url else None,
            "description": description, "items": items}


def parse_opml(opml_xml: str, *, max_feeds: int = 300) -> list[dict]:
    """Extract feed definitions from standard OPML 1.0 / 2.0 XML safely."""
    try:
        root = ET.fromstring(opml_xml.encode("utf-8"))
    except Exception as exc:
        raise Problem(422, "invalid_opml", f"OPML 格式无效：{exc}") from None
    results: list[dict] = []
    seen_urls: set[str] = set()

    def walk(node, folder: str):
        for child in node:
            if _strip_ns(child.tag) != "outline":
                walk(child, folder)
                continue
            xml_url = (child.attrib.get("xmlUrl") or child.attrib.get("xmlurl") or "").strip()
            label = (child.attrib.get("title") or child.attrib.get("text") or "").strip()
            if xml_url:
                if xml_url in seen_urls or len(results) >= max_feeds:
                    continue
                seen_urls.add(xml_url)
                results.append({
                    "url": xml_url,
                    "title": (label or xml_url)[:300],
                    "site_url": (child.attrib.get("htmlUrl") or child.attrib.get("htmlurl") or "")[:2048] or None,
                    "category": folder or "ai",
                    "description": (child.attrib.get("description") or "")[:1000],
                })
            else:
                walk(child, label or folder)

    walk(root, "")
    return results

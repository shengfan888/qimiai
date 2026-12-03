"""Unit tests for tidings-rss radar parser, SSRF guard, OPML import, and curated catalog."""
import pytest
from fde.core.errors import Problem
from fde.radar.catalog_data import BUNDLES, CATEGORIES, CURATED_FEEDS
from fde.radar.parser import html_to_markdown, is_noise, parse_feed, parse_opml, validate_public_url


def test_catalog_covers_all_14_categories_and_top200():
    assert len(CATEGORIES) == 14
    assert any(b["id"] == "top200" for b in BUNDLES)
    covered = {f["category"] for f in CURATED_FEEDS}
    assert covered == {c["id"] for c in CATEGORIES}
    assert all(f["url"].startswith(("http://", "https://")) for f in CURATED_FEEDS)


def test_ssrf_guard_rejects_local_and_private_urls():
    assert validate_public_url("https://zed.dev/blog.rss") == "https://zed.dev/blog.rss"
    for bad in (
        "http://127.0.0.1:8000/feed",
        "http://169.254.169.254/latest/meta-data/",
        "http://10.0.0.5/rss.xml",
        "http://localhost/feed",
        "https://service.internal/feed",
        "file:///etc/passwd",
        "https://user:pass@example.com/feed",
    ):
        with pytest.raises(Problem):
            validate_public_url(bad)


def test_parse_rss_atom_json_and_opml():
    rss = b"""<?xml version="1.0" encoding="UTF-8"?>
    <rss version="2.0"><channel>
      <title>Arch Weekly</title>
      <link>https://example.com</link>
      <item>
        <title>ACP Protocol Deep Dive</title>
        <link>https://example.com/acp</link>
        <guid>acp-1</guid>
        <description><![CDATA[<p>Unified <b>ACP</b> agents with <a href="https://zed.dev">Zed</a>.</p>]]></description>
        <enclosure url="https://cdn.example.com/ep1.mp3" type="audio/mpeg" />
      </item>
      <item>
        <title>We're Hiring Senior Engineer (Sponsored)</title>
        <link>https://example.com/jobs</link>
        <guid>job-1</guid>
        <description>Apply now!</description>
      </item>
    </channel></rss>"""
    parsed_rss = parse_feed(rss, "https://example.com/rss")
    assert parsed_rss["title"] == "Arch Weekly"
    assert len(parsed_rss["items"]) == 2
    assert parsed_rss["items"][0]["audio_url"] == "https://cdn.example.com/ep1.mp3"
    assert not parsed_rss["items"][0]["noise_filtered"]
    assert parsed_rss["items"][1]["noise_filtered"]

    atom = b"""<?xml version="1.0" encoding="utf-8"?>
    <feed xmlns="http://www.w3.org/2005/Atom">
      <title>Atom Feed</title>
      <entry>
        <id>urn:uuid:1</id>
        <title>Local-first Sync</title>
        <link href="https://example.com/local-first"/>
        <updated>2026-12-01T10:00:00Z</updated>
        <summary>SQLite WAL patterns</summary>
      </entry>
    </feed>"""
    parsed_atom = parse_feed(atom, "https://example.com/atom")
    assert parsed_atom["items"][0]["title"] == "Local-first Sync"

    jf = b'{"version":"https://jsonfeed.org/version/1.1","title":"JF","items":[{"id":"1","url":"https://example.com/j1","title":"JSON Entry","content_text":"Hello"}]}'
    parsed_jf = parse_feed(jf, "https://example.com/feed.json")
    assert parsed_jf["items"][0]["content_markdown"] == "Hello"

    opml = """<?xml version="1.0" encoding="UTF-8"?>
    <opml version="2.0"><body>
      <outline text="ai">
        <outline text="OpenAI" xmlUrl="https://openai.com/news/rss.xml" htmlUrl="https://openai.com"/>
        <outline text="Zed" xmlUrl="https://zed.dev/blog.rss" htmlUrl="https://zed.dev"/>
      </outline>
    </body></opml>"""
    feeds = parse_opml(opml)
    assert len(feeds) == 2
    assert feeds[0]["category"] == "ai"
    assert "Zed" in html_to_markdown("<p>Hello <script>evil()</script>Zed</p>")
    assert "evil" not in html_to_markdown("<p>Hello <script>evil()</script>Zed</p>")
    assert is_noise("限时优惠广告推广", "")

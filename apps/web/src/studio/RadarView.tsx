import { useMemo, useState } from 'react';
import {
  BookmarkCheck,
  BookmarkPlus,
  ExternalLink,
  Headphones,
  Plus,
  Radio,
  RefreshCw,
  Sparkles,
  Star,
  Upload,
} from 'lucide-react';
import { text, type Page, type Row } from '../../../../packages/workbench/src/api';
import { useRefresh, useResource, useRuntime } from '../../../../packages/workbench/src/runtime';
import { date, ErrorNotice, Loading } from '../../../../packages/workbench/src/ui';
import { useStudio } from './theme';

type RadarCategory = { id: string; name: string; icon: string; description: string; feed_count: number };
type RadarBundle = { id: string; name: string; description: string; categories: string[]; feed_count: number };
type RadarCatalog = { categories: RadarCategory[]; bundles: RadarBundle[]; feeds: Row[] };
type RadarCluster = {
  id: string;
  project_id?: string | null;
  title: string;
  why_it_matters: string;
  key_facts: string[];
  entry_ids: string[];
  entry_count: number;
  category: string;
  created_at: string;
};

const QUICK_FILTERS = [
  { id: 'clusters', label: '✨ AI 雷达简报' },
  { id: 'all', label: '全部动态' },
  { id: 'ai', label: 'AI 与大模型' },
  { id: 'architecture', label: '工程架构' },
  { id: 'strategy', label: '商业战略' },
  { id: 'blogs', label: '独立博客' },
  { id: 'podcasts', label: '🎧 播客' },
  { id: 'starred', label: '★ 已星标' },
];

export function RadarView({ projectID }: { projectID?: string }) {
  const { api } = useRuntime();
  const refresh = useRefresh();
  const studio = useStudio();

  const [filter, setFilter] = useState<string>('clusters');
  const [searchText, setSearchText] = useState('');
  const [popoverOpen, setPopoverOpen] = useState(false);
  const [customUrl, setCustomUrl] = useState('');
  const [opmlText, setOpmlText] = useState('');
  const [showOpml, setShowOpml] = useState(false);
  const [subScopeProject, setSubScopeProject] = useState(projectID || '');
  const [busyAction, setBusyAction] = useState('');

  const catalogQuery = useResource<RadarCatalog>(api.path('/radar/catalog'));
  const subsQuery = useResource<{ items: Row[] }>(
    api.path(projectID ? `/radar/subscriptions?project_id=${encodeURIComponent(projectID)}` : '/radar/subscriptions'),
  );
  const clustersQuery = useResource<{ items: RadarCluster[] }>(
    api.path(projectID ? `/radar/clusters?project_id=${encodeURIComponent(projectID)}` : '/radar/clusters'),
  );
  const entriesPath = useMemo(() => {
    const qs = new URLSearchParams({ limit: '50' });
    if (projectID) qs.set('project_id', projectID);
    if (searchText.trim()) qs.set('q', searchText.trim());
    if (filter === 'starred') qs.set('starred_only', 'true');
    else if (filter === 'podcasts') qs.set('media_kind', 'podcast');
    else if (!['clusters', 'all'].includes(filter)) qs.set('category', filter);
    return api.path(`/radar/entries?${qs.toString()}`);
  }, [api, filter, projectID, searchText]);

  const entriesQuery = useResource<Page<Row>>(entriesPath);
  const projectsQuery = useResource<Page<Row>>(api.path('/projects'));

  const subscriptions = subsQuery.data?.items ?? [];
  const clusters = clustersQuery.data?.items ?? [];
  const entries = entriesQuery.data?.items ?? [];
  const projects = projectsQuery.data?.items ?? [];

  async function subscribeBundle(bundleId: string, label: string) {
    setBusyAction(bundleId);
    try {
      const payload: Record<string, unknown> = {
        bundle_id: bundleId,
        scope: subScopeProject ? 'project' : 'personal',
        ...(subScopeProject ? { project_id: subScopeProject } : {}),
      };
      const res = await api.write<{ items: Row[] }>('/v1/radar/subscriptions', payload);
      studio.notify({
        title: `已订阅「${label}」`,
        detail: `成功接入 ${res.items.length} 个精选信源，正在为你拉取最新动态…`,
        tone: 'ok',
      });
      refresh();
      void triggerRefresh(true);
    } catch (err) {
      studio.notify({ title: '订阅失败', detail: err instanceof Error ? err.message : '请稍后重试', tone: 'warn' });
    } finally {
      setBusyAction('');
    }
  }

  async function subscribeCategory(catId: string, label: string) {
    setBusyAction(`cat:${catId}`);
    try {
      await api.write('/v1/radar/subscriptions', {
        category: catId,
        scope: subScopeProject ? 'project' : 'personal',
        ...(subScopeProject ? { project_id: subScopeProject } : {}),
      });
      studio.notify({ title: `已开启「${label}」领域雷达`, tone: 'ok' });
      refresh();
    } catch (err) {
      studio.notify({ title: '订阅失败', detail: err instanceof Error ? err.message : '请稍后重试', tone: 'warn' });
    } finally {
      setBusyAction('');
    }
  }

  async function subscribeCustomUrl() {
    if (!customUrl.trim()) return;
    setBusyAction('url');
    try {
      await api.write('/v1/radar/subscriptions', {
        url: customUrl.trim(),
        scope: subScopeProject ? 'project' : 'personal',
        ...(subScopeProject ? { project_id: subScopeProject } : {}),
      });
      setCustomUrl('');
      studio.notify({ title: '已添加自定义订阅源', detail: '已通过 SSRF 安全校验并加入抓取队列', tone: 'ok' });
      refresh();
    } catch (err) {
      studio.notify({ title: '添加失败', detail: err instanceof Error ? err.message : '请检查链接是否为公开 RSS/Atom 地址', tone: 'warn' });
    } finally {
      setBusyAction('');
    }
  }

  async function importOpml() {
    if (!opmlText.trim()) return;
    setBusyAction('opml');
    try {
      const res = await api.write<{ imported_count: number; skipped_count: number }>('/v1/radar/subscriptions/opml', {
        opml_xml: opmlText,
        scope: subScopeProject ? 'project' : 'personal',
        ...(subScopeProject ? { project_id: subScopeProject } : {}),
      });
      setOpmlText('');
      setShowOpml(false);
      studio.notify({
        title: `OPML 导入完成：新增 ${res.imported_count} 个源`,
        detail: res.skipped_count ? `已跳过 ${res.skipped_count} 个重复或受限地址` : undefined,
        tone: 'ok',
      });
      refresh();
    } catch (err) {
      studio.notify({ title: 'OPML 导入失败', detail: err instanceof Error ? err.message : '请确认 XML 格式正确', tone: 'warn' });
    } finally {
      setBusyAction('');
    }
  }

  async function triggerRefresh(silent = false) {
    setBusyAction('refresh');
    try {
      const res = await api.write<{ checked_sources: number; new_entries: number; failed_sources: number }>(
        '/v1/radar/refresh',
        { force: true },
      );
      if (res.new_entries > 0) {
        await api.write('/v1/radar/clusters/generate', {
          ...(projectID ? { project_id: projectID } : {}),
          window_hours: 72,
        });
      }
      if (!silent) {
        studio.notify({
          title: `雷达巡检完成：新增 ${res.new_entries} 条情报`,
          detail: `检查了 ${res.checked_sources} 个信源${res.failed_sources ? `，${res.failed_sources} 个源暂时不可达已自动退避` : ''}`,
          tone: 'ok',
        });
      }
      refresh();
    } catch (err) {
      if (!silent) {
        studio.notify({ title: '刷新未完成', detail: err instanceof Error ? err.message : '当前环境可能离线', tone: 'warn' });
      }
    } finally {
      setBusyAction('');
    }
  }

  async function clipEntry(entry: Row, targetProject?: string) {
    try {
      const res = await api.write<{ material_id: string; title: string }>(
        `/v1/radar/entries/${entry.id}/clip`,
        { ...(targetProject || projectID ? { project_id: targetProject || projectID } : {}) },
      );
      studio.notify({
        title: `已剪藏「${res.title}」`,
        detail: targetProject || projectID ? '已固化为项目私有资料（保留原始链接）' : '已固化到个人资料库，可随时归项目',
        tone: 'ok',
      });
      refresh();
    } catch (err) {
      studio.notify({ title: '剪藏失败', detail: err instanceof Error ? err.message : '请稍后重试', tone: 'warn' });
    }
  }

  async function toggleStar(entry: Row) {
    try {
      await api.write(`/v1/radar/entries/${entry.id}`, { starred: !entry.starred }, { method: 'PATCH' });
      refresh();
    } catch {
      /* noop */
    }
  }

  async function openEntryInDrawer(entry: Row) {
    try {
      const detail = await api.read<Row>(`/v1/radar/entries/${entry.id}`);
      if (!detail.read) {
        void api.write(`/v1/radar/entries/${entry.id}`, { read: true }, { method: 'PATCH' }).then(() => refresh()).catch(() => undefined);
      }
      const isPodcast = detail.media_kind === 'podcast' && typeof detail.audio_url === 'string';
      studio.openDrawer({
        tab: isPodcast ? 'audio' : 'canvas',
        title: text(detail, 'title'),
        subtitle: `${text(detail, 'source_title')} · ${date(detail.published_at)}`,
        markdown: text(detail, 'content_markdown') || text(detail, 'summary'),
        aiSummary: typeof detail.ai_summary === 'string' ? detail.ai_summary : undefined,
        bilingualMarkdown: typeof detail.bilingual_markdown === 'string' ? detail.bilingual_markdown : undefined,
        sourceUrl: text(detail, 'url'),
        entryId: detail.id,
        audioUrl: typeof detail.audio_url === 'string' ? detail.audio_url : undefined,
        projectId: projectID,
        onAdoptProject: () => void clipEntry(detail, projectID),
        onHandoffAgent: (personaId) => {
          studio.launchAgentWithHandoff({
            personaId,
            projectId: projectID,
            title: `研判：${text(detail, 'title').slice(0, 40)}`,
            sourceLabel: text(detail, 'source_title'),
            prompt: `请结合我们的项目背景，深度研判以下外部行业情报的价值、机会与风险：\n\n标题：${text(detail, 'title')}\n来源：${text(detail, 'source_title')} (${text(detail, 'url')})\n\n核心摘要：\n${(text(detail, 'content_markdown') || text(detail, 'summary')).slice(0, 2600)}`,
          });
        },
      });
    } catch (err) {
      studio.notify({ title: '读取原文失败', detail: err instanceof Error ? err.message : '请重试', tone: 'warn' });
    }
  }

  return (
    <div style={{ maxWidth: 1080, margin: '0 auto', display: 'flex', flexDirection: 'column', gap: 18 }}>
      {/* Header + Pill Filter Strip + Subscribe Popover */}
      <div style={{ display: 'flex', alignItems: 'center', justifyContent: 'space-between', flexWrap: 'wrap', gap: 12 }}>
        <h1 style={{ margin: 0, fontSize: 20, letterSpacing: '-0.02em', display: 'flex', alignItems: 'center', gap: 8 }}>
          <Radio size={18} style={{ color: 'var(--studio-accent)' }} />
          {projectID ? '项目哨兵' : '情报雷达'}
        </h1>

        <div style={{ display: 'flex', alignItems: 'center', gap: 8, position: 'relative' }}>
          <button
            type="button"
            className="studio-pill is-soft"
            disabled={busyAction === 'refresh'}
            onClick={() => void triggerRefresh(false)}
          >
            <RefreshCw size={14} className={busyAction === 'refresh' ? 'spin' : undefined} />
            {busyAction === 'refresh' ? '巡检中…' : `刷新 (${subscriptions.length} 源)`}
          </button>

          <button
            type="button"
            className="studio-pill is-solid"
            onClick={() => setPopoverOpen((open) => !open)}
          >
            <Plus size={14} /> 订阅源包
          </button>

          {/* Popover: Tidings Top 200, 14 Categories, Custom URL, OPML */}
          {popoverOpen && (
            <div className="studio-popover">
              <div style={{ display: 'flex', justifyContent: 'space-between', alignItems: 'center', marginBottom: 10 }}>
                <strong style={{ fontSize: 14 }}>✨ tidings-rss 精选源包（3 秒配齐）</strong>
                <button type="button" className="studio-pill" style={{ height: 24, padding: '0 8px' }} onClick={() => setPopoverOpen(false)}>
                  收起
                </button>
              </div>

              {projects.length > 0 && !projectID && (
                <div style={{ marginBottom: 10 }}>
                  <select
                    className="select"
                    style={{ width: '100%', height: 32, borderRadius: 10, fontSize: 12.5 }}
                    value={subScopeProject}
                    onChange={(e) => setSubScopeProject(e.target.value)}
                  >
                    <option value="">订阅到：个人情报雷达</option>
                    {projects.map((p) => (
                      <option key={p.id} value={p.id}>
                        绑定项目哨兵：{text(p, 'name')}
                      </option>
                    ))}
                  </select>
                </div>
              )}

              <div style={{ display: 'grid', gridTemplateColumns: 'repeat(auto-fit, minmax(230px, 1fr))', gap: 8, marginBottom: 12 }}>
                {(catalogQuery.data?.bundles ?? []).map((bundle) => (
                  <div key={bundle.id} className="lively-card tint-amber" style={{ padding: '10px 12px', display: 'flex', flexDirection: 'column', justifyContent: 'space-between', gap: 8 }}>
                    <div>
                      <div style={{ fontWeight: 600, fontSize: 13 }}>{bundle.name}</div>
                      <div style={{ fontSize: 11.5, color: 'var(--studio-text-2)', marginTop: 2 }}>{bundle.description}</div>
                    </div>
                    <button
                      type="button"
                      className="studio-pill is-solid"
                      style={{ height: 26, fontSize: 11.5, alignSelf: 'flex-start' }}
                      disabled={busyAction === bundle.id}
                      onClick={() => void subscribeBundle(bundle.id, bundle.name)}
                    >
                      {busyAction === bundle.id ? '接入中…' : `一键订阅 (${bundle.feed_count})`}
                    </button>
                  </div>
                ))}
              </div>

              <div style={{ fontSize: 12, fontWeight: 600, color: 'var(--studio-text-2)', marginBottom: 6 }}>
                按 14 大领域订阅
              </div>
              <div style={{ display: 'flex', flexWrap: 'wrap', gap: 6, marginBottom: 14 }}>
                {(catalogQuery.data?.categories ?? []).map((cat) => (
                  <button
                    key={cat.id}
                    type="button"
                    className="studio-pill is-soft"
                    style={{ height: 26, fontSize: 11.5 }}
                    disabled={busyAction === `cat:${cat.id}`}
                    onClick={() => void subscribeCategory(cat.id, cat.name)}
                  >
                    + {cat.name} ({cat.feed_count})
                  </button>
                ))}
              </div>

              <div style={{ borderTop: '1px solid var(--studio-border)', paddingTop: 10, display: 'flex', flexDirection: 'column', gap: 8 }}>
                <div style={{ display: 'flex', gap: 6 }}>
                  <input
                    className="input"
                    style={{ flex: 1, height: 32, borderRadius: 10, fontSize: 12.5 }}
                    placeholder="粘贴任意 RSS / Atom / JSON Feed 网址…"
                    value={customUrl}
                    onChange={(e) => setCustomUrl(e.target.value)}
                  />
                  <button
                    type="button"
                    className="studio-pill is-soft"
                    disabled={!customUrl.trim() || busyAction === 'url'}
                    onClick={() => void subscribeCustomUrl()}
                  >
                    添加
                  </button>
                </div>

                <button
                  type="button"
                  className="studio-pill"
                  style={{ alignSelf: 'flex-start', fontSize: 12, padding: '0 6px' }}
                  onClick={() => setShowOpml((v) => !v)}
                >
                  <Upload size={13} /> {showOpml ? '收起 OPML 导入' : '批量导入 tidings-rss / 自定义 OPML XML'}
                </button>

                {showOpml && (
                  <div style={{ display: 'flex', flexDirection: 'column', gap: 6 }}>
                    <textarea
                      className="textarea"
                      rows={4}
                      style={{ borderRadius: 10, fontSize: 12 }}
                      placeholder="粘贴 tidings-top200.opml 或任意 OPML 文件内容…"
                      value={opmlText}
                      onChange={(e) => setOpmlText(e.target.value)}
                    />
                    <button
                      type="button"
                      className="studio-pill is-solid"
                      style={{ alignSelf: 'flex-end' }}
                      disabled={!opmlText.trim() || busyAction === 'opml'}
                      onClick={() => void importOpml()}
                    >
                      {busyAction === 'opml' ? '导入中…' : '解析并导入 OPML'}
                    </button>
                  </div>
                )}
              </div>
            </div>
          )}
        </div>
      </div>

      {/* Filter Pills + Quick Search */}
      <div style={{ display: 'flex', alignItems: 'center', justifyContent: 'space-between', flexWrap: 'wrap', gap: 8 }}>
        <div style={{ display: 'flex', alignItems: 'center', gap: 6, flexWrap: 'wrap' }}>
          {QUICK_FILTERS.map((item) => (
            <button
              key={item.id}
              type="button"
              className={`studio-pill${filter === item.id ? ' is-active' : ' is-soft'}`}
              onClick={() => setFilter(item.id)}
            >
              {item.label}
            </button>
          ))}
        </div>
        <input
          className="input"
          style={{ width: 220, height: 32, borderRadius: 999, padding: '0 12px', fontSize: 12.5 }}
          placeholder="筛选关键词…"
          value={searchText}
          onChange={(e) => setSearchText(e.target.value)}
        />
      </div>

      <ErrorNotice error={entriesQuery.error || clustersQuery.error} />

      {/* Empty Onboarding Card if No Subscriptions Yet */}
      {!subsQuery.isPending && subscriptions.length === 0 && (
        <div className="lively-card tint-amber" style={{ padding: 24, display: 'flex', flexDirection: 'column', gap: 12 }}>
          <div style={{ fontSize: 16, fontWeight: 700 }}>🌟 开启你的 24 小时外部行业情报雷达</div>
          <p style={{ margin: 0, fontSize: 13.5, color: 'var(--studio-text-2)', lineHeight: 1.65 }}>
            不用到处搜 RSS 地址。点一下即可接入 <strong>tidings-rss 黄金精选源包</strong>（覆盖 AI 实验室、首席架构博客、企业商业战略、中英独立作者与深度播客），后台自动去噪并生成每日情报脉冲。
          </p>
          <div style={{ display: 'flex', gap: 8, flexWrap: 'wrap' }}>
            <button
              type="button"
              className="studio-pill is-solid"
              disabled={Boolean(busyAction)}
              onClick={() => void subscribeBundle('top200', 'Tidings Top 200 黄金精选包')}
            >
              <Sparkles size={14} /> 一键接入 Top 200 精选包
            </button>
            <button
              type="button"
              className="studio-pill is-soft"
              disabled={Boolean(busyAction)}
              onClick={() => void subscribeBundle('ai-architect', 'AI 与首席架构师雷达包')}
            >
              🏛️ AI 与架构师雷达包
            </button>
            <button
              type="button"
              className="studio-pill is-soft"
              disabled={Boolean(busyAction)}
              onClick={() => void subscribeBundle('enterprise-strategy', '企业战略与 FDE 商业洞察包')}
            >
              🧭 企业战略洞察包
            </button>
          </div>
        </div>
      )}

      {/* AI Radar Pulse Briefs Section */}
      {filter === 'clusters' && clusters.length > 0 && (
        <section style={{ display: 'flex', flexDirection: 'column', gap: 10 }}>
          <div style={{ display: 'flex', alignItems: 'center', justifyContent: 'space-between' }}>
            <h2 style={{ margin: 0, fontSize: 15, fontWeight: 700 }}>✨ AI 雷达脉冲简报（已自动过滤招聘与营销噪音）</h2>
            <button
              type="button"
              className="studio-pill"
              onClick={() =>
                void api
                  .write('/v1/radar/clusters/generate', { ...(projectID ? { project_id: projectID } : {}), window_hours: 72 })
                  .then(() => refresh())
              }
            >
              <Sparkles size={13} /> 重新聚类
            </button>
          </div>
          <div className="radar-pulse-grid">
            {clusters.map((cluster, idx) => {
              const tints = ['tint-amber', 'tint-blue', 'tint-emerald', 'tint-rose', 'tint-violet'];
              return (
                <article key={cluster.id} className={`lively-card ${tints[idx % tints.length]}`} style={{ display: 'flex', flexDirection: 'column', gap: 10 }}>
                  <div style={{ display: 'flex', alignItems: 'center', justifyContent: 'space-between', gap: 8 }}>
                    <span className="studio-pill is-active" style={{ height: 22, fontSize: 11, padding: '0 8px' }}>
                      聚合 {cluster.entry_count} 篇信源
                    </span>
                    <span style={{ fontSize: 11.5, color: 'var(--studio-text-3)' }}>{date(cluster.created_at)}</span>
                  </div>
                  <h3 style={{ margin: 0, fontSize: 15, lineHeight: 1.4 }}>{cluster.title}</h3>
                  <p style={{ margin: 0, fontSize: 12.5, color: 'var(--studio-text-2)', lineHeight: 1.55 }}>
                    {cluster.why_it_matters}
                  </p>
                  <ul style={{ margin: 0, paddingLeft: 16, fontSize: 12.5, color: 'var(--studio-text)', display: 'flex', flexDirection: 'column', gap: 4 }}>
                    {cluster.key_facts.map((fact, i) => (
                      <li key={i}>{fact}</li>
                    ))}
                  </ul>
                  <div style={{ display: 'flex', gap: 6, flexWrap: 'wrap', marginTop: 'auto', paddingTop: 4 }}>
                    <button
                      type="button"
                      className="studio-pill is-solid"
                      style={{ height: 28, fontSize: 12 }}
                      onClick={() =>
                        studio.launchAgentWithHandoff({
                          personaId: cluster.category === 'strategy' || cluster.category === 'industry' ? 'builtin-strategist' : 'builtin-architect',
                          projectId: projectID,
                          title: cluster.title.slice(0, 42),
                          sourceLabel: 'AI 情报雷达脉冲',
                          prompt: `请基于以下 AI 雷达聚合简报，结合当前项目目标与约束给出战略/架构应对建议：\n\n主题：${cluster.title}\n为什么重要：${cluster.why_it_matters}\n核心动态：\n${cluster.key_facts.map((f) => `- ${f}`).join('\n')}`,
                        })
                      }
                    >
                      ↗ 交给专家角色研判
                    </button>
                    <button
                      type="button"
                      className="studio-pill is-soft"
                      style={{ height: 28, fontSize: 12 }}
                      onClick={() => setFilter(cluster.category)}
                    >
                      看该领域原文
                    </button>
                  </div>
                </article>
              );
            })}
          </div>
        </section>
      )}

      {/* Clean Magazine Stream of Entries */}
      <section style={{ display: 'flex', flexDirection: 'column', gap: 10 }}>
        <div style={{ display: 'flex', alignItems: 'center', justifyContent: 'space-between' }}>
          <h2 style={{ margin: 0, fontSize: 15, fontWeight: 700 }}>
            {filter === 'clusters' ? '📰 最新精选原文流（点击在右侧抽屉精读）' : '📰 筛选结果'}
          </h2>
          <span style={{ fontSize: 12, color: 'var(--studio-text-3)' }}>共 {entries.length} 条</span>
        </div>

        {entriesQuery.isPending ? (
          <Loading />
        ) : entries.length === 0 ? (
          <div className="lively-card" style={{ textAlign: 'center', padding: 28, color: 'var(--studio-text-2)' }}>
            当前筛选下暂无条目。{subscriptions.length > 0 ? '点击右上角「刷新」拉取最新源内容。' : '先点右上角「＋ 订阅源包」一键开启雷达。'}
          </div>
        ) : (
          <div className="radar-entry-list">
            {entries.map((entry) => (
              <article
                key={entry.id}
                className="lively-card is-clickable"
                style={{ padding: '13px 16px', opacity: entry.read ? 0.78 : 1 }}
                onClick={() => void openEntryInDrawer(entry)}
              >
                <div style={{ display: 'flex', alignItems: 'flex-start', justifyContent: 'space-between', gap: 12 }}>
                  <div style={{ flex: 1, minWidth: 0 }}>
                    <div style={{ display: 'flex', alignItems: 'center', gap: 8, fontSize: 11.5, color: 'var(--studio-text-3)', marginBottom: 4 }}>
                      <strong style={{ color: 'var(--studio-accent)' }}>{text(entry, 'source_title')}</strong>
                      <span>·</span>
                      <span>{date(entry.published_at)}</span>
                      {entry.media_kind === 'podcast' && <span>· 🎧 播客</span>}
                      {Boolean(entry.clipped_material_id) && <span style={{ color: '#059669' }}>· ✓ 已剪藏入资料</span>}
                    </div>
                    <h3 style={{ margin: 0, fontSize: 15, lineHeight: 1.4 }}>{text(entry, 'title')}</h3>
                    {text(entry, 'summary') && (
                      <p style={{ margin: '5px 0 0', fontSize: 13, color: 'var(--studio-text-2)', lineHeight: 1.55, display: '-webkit-box', WebkitLineClamp: 2, WebkitBoxOrient: 'vertical', overflow: 'hidden' }}>
                        {text(entry, 'summary')}
                      </p>
                    )}
                  </div>

                  <div style={{ display: 'flex', alignItems: 'center', gap: 4, flexShrink: 0 }} onClick={(e) => e.stopPropagation()}>
                    {entry.media_kind === 'podcast' && (
                      <button type="button" className="studio-pill is-soft" style={{ height: 28, fontSize: 12 }} onClick={() => void openEntryInDrawer(entry)}>
                        <Headphones size={13} /> 收听
                      </button>
                    )}
                    <button
                      type="button"
                      className="studio-pill is-soft"
                      style={{ height: 28, fontSize: 12 }}
                      onClick={() => void clipEntry(entry, projectID)}
                      title="固化为正式资料（保留原文链接）"
                    >
                      {entry.clipped_material_id ? <BookmarkCheck size={13} /> : <BookmarkPlus size={13} />}
                      {entry.clipped_material_id ? '已剪藏' : '剪藏'}
                    </button>
                    <button
                      type="button"
                      className={`studio-pill${entry.starred ? ' is-active' : ''}`}
                      style={{ width: 28, height: 28, padding: 0 }}
                      onClick={() => void toggleStar(entry)}
                      aria-label="星标"
                    >
                      <Star size={14} fill={entry.starred ? 'currentColor' : 'none'} />
                    </button>
                    <a
                      className="studio-pill"
                      style={{ width: 28, height: 28, padding: 0 }}
                      href={text(entry, 'url')}
                      target="_blank"
                      rel="noreferrer"
                      aria-label="打开原文"
                    >
                      <ExternalLink size={13} />
                    </a>
                  </div>
                </div>
              </article>
            ))}
          </div>
        )}
      </section>
    </div>
  );
}

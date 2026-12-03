import { useState } from 'react';
import {
  ArrowRight,
  ChevronDown,
  ChevronRight,
  CircleCheck,
  Compass,
  FolderOpen,
  Inbox,
  Radio,
  Send,
  Sparkles,
} from 'lucide-react';
import { text, type Page, type Row } from '../../../../packages/workbench/src/api';
import { navigate, route, useResource, useRuntime } from '../../../../packages/workbench/src/runtime';
import { date, ErrorNotice, Loading } from '../../../../packages/workbench/src/ui';
import { FALLBACK_PERSONAS, useStudio } from './theme';

export function TodayFocus({
  cloudConnected = true,
  localMaterials,
  onOpenLocalMaterial,
  onNativeLogin,
  onOpenSettings,
}: {
  cloudConnected?: boolean;
  localMaterials?: Array<{ id: string; title: string; kind: string; updatedAt: string; syncState?: string }>;
  onOpenLocalMaterial?: (id: string) => void;
  onNativeLogin?: () => void;
  onOpenSettings?: () => void;
}) {
  const { api, actor } = useRuntime();
  const studio = useStudio();
  const [quickPrompt, setQuickPrompt] = useState('');
  const [selectedPersona, setSelectedPersona] = useState(FALLBACK_PERSONAS[0].id);

  // Collapsible sections — fold empty/secondary sections cleanly
  const [radarExpanded, setRadarExpanded] = useState(false);
  const [noticesExpanded, setNoticesExpanded] = useState(true);
  const [materialsExpanded, setMaterialsExpanded] = useState(true);
  const [projectsExpanded, setProjectsExpanded] = useState(true);

  const projectsQuery = useResource<Page<Row>>(cloudConnected ? api.path('/projects') : undefined);
  const inboxQuery = useResource<Page<Row>>(cloudConnected ? api.path('/materials?limit=6') : undefined);
  const noticesQuery = useResource<Page<Row>>(cloudConnected ? api.path('/notifications?unread_only=true') : undefined);
  const clustersQuery = useResource<{ items: Row[] }>(cloudConnected ? api.path('/radar/clusters?limit=3') : undefined);

  const projects = projectsQuery.data?.items ?? [];
  const materials =
    localMaterials && localMaterials.length > 0
      ? localMaterials
      : (inboxQuery.data?.items ?? []).map((m) => ({
          id: m.id,
          title: text(m, 'title') || '未命名资料',
          kind: text(m, 'kind') || 'note',
          updatedAt: text(m, 'updated_at') || text(m, 'created_at'),
          syncState: 'synced',
        }));
  const notices = noticesQuery.data?.items ?? [];
  const clusters = clustersQuery.data?.items ?? [];

  const activePersona = FALLBACK_PERSONAS.find((p) => p.id === selectedPersona) ?? FALLBACK_PERSONAS[0];

  function submitQuickLaunch() {
    studio.launchAgentWithHandoff({
      personaId: selectedPersona,
      prompt: quickPrompt.trim(),
      title: quickPrompt.trim().slice(0, 36) || activePersona.name,
    });
    setQuickPrompt('');
  }

  return (
    <div data-persona={activePersona.tone} style={{ maxWidth: 980, margin: '0 auto', display: 'flex', flexDirection: 'column', gap: 16 }}>
      {/* Single-line Greeting + Compact Status Action */}
      <div style={{ display: 'flex', alignItems: 'center', justifyContent: 'space-between', gap: 10, flexWrap: 'wrap' }}>
        <h1 style={{ margin: 0, fontSize: 22, letterSpacing: '-0.03em' }}>
          你好，{actor.display_name || '本机工作区'}
        </h1>
        {!cloudConnected && (
          <div style={{ display: 'flex', alignItems: 'center', gap: 6 }}>
            {onNativeLogin && (
              <button type="button" className="studio-pill is-solid" style={{ height: 28, fontSize: 12 }} onClick={onNativeLogin}>
                连接云端
              </button>
            )}
            {onOpenSettings && (
              <button type="button" className="studio-pill is-soft" style={{ height: 28, fontSize: 12 }} onClick={onOpenSettings}>
                设置
              </button>
            )}
          </div>
        )}
      </div>

      {/* Zero-Modal Instant Composer */}
      <div className="agent-composer-shell">
        <div style={{ display: 'flex', gap: 5, flexWrap: 'wrap' }}>
          {FALLBACK_PERSONAS.map((persona) => (
            <button
              key={persona.id}
              type="button"
              className={`studio-pill${selectedPersona === persona.id ? ' is-active' : ' is-soft'}`}
              style={{ height: 26, fontSize: 12, padding: '0 9px' }}
              onClick={() => setSelectedPersona(persona.id)}
              title={persona.description}
            >
              <span>{persona.badge}</span> {persona.shortName}
            </button>
          ))}
        </div>
        <div style={{ display: 'flex', alignItems: 'flex-end', gap: 8 }}>
          <textarea
            className="agent-composer-input"
            rows={2}
            style={{ minHeight: 40 }}
            placeholder={`以「${activePersona.shortName}」直接开始任务，回车开聊…`}
            value={quickPrompt}
            onChange={(e) => setQuickPrompt(e.target.value)}
            onKeyDown={(e) => {
              if (e.key === 'Enter' && !e.shiftKey && !e.nativeEvent.isComposing) {
                e.preventDefault();
                submitQuickLaunch();
              }
            }}
          />
          <button type="button" className="studio-pill is-solid" style={{ height: 32, padding: '0 14px' }} onClick={submitQuickLaunch}>
            <Send size={13} /> 开聊
          </button>
        </div>
      </div>

      {/* Collapsible Intelligence Pulse (Folded by default when empty) */}
      {cloudConnected && (
        <section className="lively-card tint-amber" style={{ padding: '10px 14px' }}>
          <div style={{ display: 'flex', alignItems: 'center', justifyContent: 'space-between', gap: 8 }}>
            <button
              type="button"
              style={{ background: 'none', border: 'none', padding: 0, cursor: 'pointer', display: 'inline-flex', alignItems: 'center', gap: 6, color: 'inherit' }}
              onClick={() => setRadarExpanded((v) => !v)}
            >
              {radarExpanded ? <ChevronDown size={14} /> : <ChevronRight size={14} />}
              <Radio size={15} style={{ color: '#d97706' }} />
              <strong style={{ fontSize: 13.5 }}>情报脉冲</strong>
              <span style={{ fontSize: 12, color: 'var(--studio-text-3)' }}>
                {clusters.length > 0 ? `${clusters.length} 组动态` : '未配源'}
              </span>
            </button>
            <a className="studio-pill is-soft" style={{ height: 24, fontSize: 11.5 }} href={route('/radar')}>
              {clusters.length > 0 ? <>进入雷达 <ArrowRight size={11} /></> : <><Sparkles size={11} /> 3 秒配源</>}
            </a>
          </div>
          {radarExpanded && clusters.length > 0 && (
            <div style={{ display: 'grid', gridTemplateColumns: 'repeat(auto-fit, minmax(240px, 1fr))', gap: 8, marginTop: 10 }}>
              {clusters.map((cluster) => (
                <div
                  key={cluster.id}
                  className="lively-card is-clickable"
                  style={{ padding: '10px 12px' }}
                  onClick={() => navigate('/radar')}
                >
                  <div style={{ fontSize: 13, fontWeight: 600, lineHeight: 1.4 }}>{text(cluster, 'title')}</div>
                  <p style={{ margin: '3px 0 0', fontSize: 12, color: 'var(--studio-text-2)', lineHeight: 1.45 }}>
                    {text(cluster, 'why_it_matters')}
                  </p>
                </div>
              ))}
            </div>
          )}
        </section>
      )}

      {/* Two-Column Collapsible Grid: Pending + Recent Materials */}
      <div style={{ display: 'grid', gridTemplateColumns: 'repeat(auto-fit, minmax(300px, 1fr))', gap: 12 }}>
        <section className="lively-card" style={{ padding: '12px 14px', display: 'flex', flexDirection: 'column', gap: 8 }}>
          <div style={{ display: 'flex', alignItems: 'center', justifyContent: 'space-between' }}>
            <button
              type="button"
              style={{ background: 'none', border: 'none', padding: 0, cursor: 'pointer', display: 'inline-flex', alignItems: 'center', gap: 6, color: 'inherit' }}
              onClick={() => setNoticesExpanded((v) => !v)}
            >
              {noticesExpanded ? <ChevronDown size={14} /> : <ChevronRight size={14} />}
              <CircleCheck size={15} style={{ color: '#059669' }} />
              <strong style={{ fontSize: 14 }}>等我处理</strong>
              {notices.length > 0 && <span style={{ fontSize: 11.5, color: 'var(--studio-text-3)' }}>({notices.length})</span>}
            </button>
            <a className="studio-pill" style={{ height: 24, fontSize: 11.5 }} href={route('/notifications')}>全部</a>
          </div>
          {noticesExpanded && (
            <>
              <ErrorNotice error={noticesQuery.error} />
              {noticesQuery.isPending && cloudConnected ? (
                <Loading />
              ) : notices.length === 0 ? (
                <p style={{ margin: 0, fontSize: 12.5, color: 'var(--studio-text-3)' }}>
                  {cloudConnected ? '暂无待办' : '离线中'}
                </p>
              ) : (
                <div style={{ display: 'flex', flexDirection: 'column', gap: 5 }}>
                  {notices.slice(0, 5).map((item) => (
                    <a key={item.id} href={route('/notifications')} className="studio-nav-item" style={{ border: '1px solid var(--studio-border)', padding: '6px 10px' }}>
                      <span style={{ flex: 1, fontSize: 12.5 }}>{text(item, 'text')}</span>
                      <span style={{ fontSize: 11, color: 'var(--studio-text-3)' }}>{date(item.occurred_at)}</span>
                    </a>
                  ))}
                </div>
              )}
            </>
          )}
        </section>

        <section className="lively-card" style={{ padding: '12px 14px', display: 'flex', flexDirection: 'column', gap: 8 }}>
          <div style={{ display: 'flex', alignItems: 'center', justifyContent: 'space-between' }}>
            <button
              type="button"
              style={{ background: 'none', border: 'none', padding: 0, cursor: 'pointer', display: 'inline-flex', alignItems: 'center', gap: 6, color: 'inherit' }}
              onClick={() => setMaterialsExpanded((v) => !v)}
            >
              {materialsExpanded ? <ChevronDown size={14} /> : <ChevronRight size={14} />}
              <Inbox size={15} style={{ color: '#2563eb' }} />
              <strong style={{ fontSize: 14 }}>近期资料</strong>
              {materials.length > 0 && <span style={{ fontSize: 11.5, color: 'var(--studio-text-3)' }}>({materials.length})</span>}
            </button>
            <a className="studio-pill" style={{ height: 24, fontSize: 11.5 }} href={route('/inbox')}>资料库</a>
          </div>
          {materialsExpanded && (
            materials.length === 0 ? (
              <p style={{ margin: 0, fontSize: 12.5, color: 'var(--studio-text-3)' }}>
                拖文件到顶栏即可投递，或按 ⌥⌘N 随手记
              </p>
            ) : (
              <div style={{ display: 'flex', flexDirection: 'column', gap: 5 }}>
                {materials.slice(0, 5).map((item) => (
                  <button
                    key={item.id}
                    type="button"
                    className="studio-nav-item"
                    style={{ border: '1px solid var(--studio-border)', padding: '6px 10px' }}
                    onClick={() => (onOpenLocalMaterial ? onOpenLocalMaterial(item.id) : navigate('/inbox'))}
                  >
                    <span style={{ flex: 1, fontSize: 12.5, overflow: 'hidden', textOverflow: 'ellipsis', whiteSpace: 'nowrap' }}>{item.title}</span>
                    <span style={{ fontSize: 11, color: 'var(--studio-text-3)' }}>{item.kind}</span>
                  </button>
                ))}
              </div>
            )
          )}
        </section>
      </div>

      {/* Collapsible Recent Projects */}
      {cloudConnected && (
        <section style={{ display: 'flex', flexDirection: 'column', gap: 8 }}>
          <div style={{ display: 'flex', alignItems: 'center', justifyContent: 'space-between' }}>
            <button
              type="button"
              style={{ background: 'none', border: 'none', padding: 0, cursor: 'pointer', display: 'inline-flex', alignItems: 'center', gap: 6, color: 'inherit' }}
              onClick={() => setProjectsExpanded((v) => !v)}
            >
              {projectsExpanded ? <ChevronDown size={14} /> : <ChevronRight size={14} />}
              <FolderOpen size={15} style={{ color: '#7c3aed' }} />
              <strong style={{ fontSize: 14 }}>项目 ({projects.length})</strong>
            </button>
            <a className="studio-pill is-soft" style={{ height: 24, fontSize: 11.5 }} href={route('/projects')}>全部项目</a>
          </div>
          {projectsExpanded && (
            projectsQuery.isPending ? (
              <Loading />
            ) : projects.length === 0 ? (
              <div className="lively-card" style={{ padding: '10px 14px', fontSize: 12.5, color: 'var(--studio-text-3)', display: 'flex', justifyContent: 'space-between', alignItems: 'center' }}>
                <span>暂无项目</span>
                <a className="studio-pill is-solid" style={{ height: 26, fontSize: 12 }} href={route('/projects')}>新建项目</a>
              </div>
            ) : (
              <div style={{ display: 'grid', gridTemplateColumns: 'repeat(auto-fill, minmax(240px, 1fr))', gap: 10 }}>
                {projects.slice(0, 6).map((proj, idx) => {
                  const tints = ['tint-blue', 'tint-emerald', 'tint-amber', 'tint-rose', 'tint-violet'];
                  return (
                    <a
                      key={proj.id}
                      href={route(`/projects/${proj.id}`)}
                      className={`lively-card is-clickable ${tints[idx % tints.length]}`}
                      style={{ textDecoration: 'none', color: 'inherit', padding: '12px 14px', display: 'flex', flexDirection: 'column', gap: 4 }}
                    >
                      <div style={{ display: 'flex', alignItems: 'center', gap: 7 }}>
                        <Compass size={14} style={{ color: 'var(--studio-accent)' }} />
                        <strong style={{ fontSize: 14 }}>{text(proj, 'name')}</strong>
                      </div>
                      {text(proj, 'description') && (
                        <p style={{ margin: 0, fontSize: 12, color: 'var(--studio-text-2)', lineHeight: 1.45 }}>
                          {text(proj, 'description')}
                        </p>
                      )}
                    </a>
                  );
                })}
              </div>
            )
          )}
        </section>
      )}
    </div>
  );
}

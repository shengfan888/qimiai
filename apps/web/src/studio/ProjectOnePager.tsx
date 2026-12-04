import { useEffect, useState } from 'react';
import {
  CheckCircle2,
  Compass,
  Edit3,
  FolderOpen,
  MessagesSquare,
  PackageCheck,
  Radio,
  Sparkles,
} from 'lucide-react';
import { text, type Page, type Row } from '../../../../packages/workbench/src/api';
import { navigate, route, useRefresh, useResource, useRuntime } from '../../../../packages/workbench/src/runtime';
import { ErrorNotice, Loading } from '../../../../packages/workbench/src/ui';
import { Conversations } from '../Conversations';
import { Overview } from '../Projects';
import { Assets, Executions, Intelligence, ProjectSettings } from '../ProjectTools';
import { Materials, Releases, Requirements, ScopeChanges, Submissions, Tasks } from '../Work';
import { RadarView } from './RadarView';
import { useStudio } from './theme';

type BriefDoc = {
  project_id: string;
  revision: number;
  goal: string;
  constraints: string[];
  decisions: string[];
  blockers: string[];
  glossary: Array<{ term: string; definition: string }>;
};

const ONE_PAGER_VIEWS = [
  { id: 'onepager', label: '一页总览', icon: Compass },
  { id: 'work', label: '需求与任务', icon: CheckCircle2 },
  { id: 'materials', label: '资料与讨论', icon: FolderOpen },
  { id: 'delivery', label: '交付与客户门户', icon: PackageCheck },
  { id: 'sentinel', label: '行业哨兵', icon: Radio },
] as const;

/** 网址里的栏目 → 一页上的大分区：旧链接全部可用（FEATURE_MAP 2.5） */
function viewFor(tab: string) {
  if (['requirements', 'tasks', 'submissions', 'materials', 'scope'].includes(tab)) return 'work';
  if (['assets', 'conversations', 'intelligence', 'executions'].includes(tab)) return 'materials';
  if (['releases', 'deliveries', 'progress', 'settings'].includes(tab)) return 'delivery';
  if (tab === 'sentinel') return 'sentinel';
  return 'onepager';
}
const subTabFor = (tab: string) => (tab === 'overview' ? 'tasks' : tab);

export function ProjectOnePager({
  projectID,
  tab = 'overview',
  itemID,
}: {
  projectID: string;
  tab?: string;
  itemID?: string;
}) {
  const { api, actor } = useRuntime();
  const refresh = useRefresh();
  const studio = useStudio();

  const [view, setView] = useState<string>(() => viewFor(tab));
  const [subTab, setSubTab] = useState(() => subTabFor(tab));
  // 同一项目里换网址（深链接、前进后退）时这个组件不会重新挂载：网址的栏目变了就跟着换分区，
  // 否则停在旧分区。页面里点分区按钮不改网址，不受影响。
  const [routeTab, setRouteTab] = useState(tab);
  if (routeTab !== tab) {
    setRouteTab(tab);
    setView(viewFor(tab));
    setSubTab(subTabFor(tab));
  }

  const projectQuery = useResource<Row>(`/v1/projects/${projectID}`);
  const briefQuery = useResource<BriefDoc>(`/v1/projects/${projectID}/brief`);
  const tasksQuery = useResource<Page<Row>>(`/v1/projects/${projectID}/tasks`);
  const materialsQuery = useResource<Page<Row>>(`/v1/materials?project_id=${encodeURIComponent(projectID)}&limit=8`);
  const sessionsQuery = useResource<Page<Row>>('/v1/agent-sessions?limit=15');

  const [editingBrief, setEditingBrief] = useState(false);
  const [goalDraft, setGoalDraft] = useState('');
  const [constraintsDraft, setConstraintsDraft] = useState('');
  const [decisionsDraft, setDecisionsDraft] = useState('');
  const [blockersDraft, setBlockersDraft] = useState('');
  const [savingBrief, setSavingBrief] = useState(false);

  useEffect(() => {
    if (!briefQuery.data) return;
    setGoalDraft(briefQuery.data.goal || '');
    setConstraintsDraft((briefQuery.data.constraints || []).join('\n'));
    setDecisionsDraft((briefQuery.data.decisions || []).join('\n'));
    setBlockersDraft((briefQuery.data.blockers || []).join('\n'));
  }, [briefQuery.data]);

  async function saveBrief() {
    setSavingBrief(true);
    try {
      const splitLines = (s: string) => s.split('\n').map((x) => x.trim()).filter(Boolean);
      const rev = briefQuery.data?.revision ?? 0;
      await api.write(
        `/v1/projects/${projectID}/brief`,
        {
          goal: goalDraft.trim(),
          constraints: splitLines(constraintsDraft),
          decisions: splitLines(decisionsDraft),
          blockers: splitLines(blockersDraft),
          glossary: briefQuery.data?.glossary ?? [],
        },
        { method: 'PUT', revision: rev },
      );
      setEditingBrief(false);
      studio.notify({ title: '项目活态简报已更新', detail: '新建该项目的任何 Agent 窗口将自动挂载最新共识', tone: 'ok' });
      refresh();
    } catch (err) {
      studio.notify({ title: '保存简报失败', detail: err instanceof Error ? err.message : '请刷新重试', tone: 'warn' });
    } finally {
      setSavingBrief(false);
    }
  }

  if (projectQuery.isPending) return <Loading />;
  if (projectQuery.error || !projectQuery.data) return <ErrorNotice error={projectQuery.error} retry={() => void projectQuery.refetch()} />;

  const project = projectQuery.data;
  const own = actor.is_admin || text(project, 'my_role') === 'owner';
  const edit = actor.is_admin || ['owner', 'editor'].includes(text(project, 'my_role'));
  const brief = briefQuery.data;
  const tasks = tasksQuery.data?.items ?? [];
  const materials = materialsQuery.data?.items ?? [];
  const projectSessions = (sessionsQuery.data?.items ?? []).filter((s) => s.project_id === projectID);

  return (
    <div style={{ maxWidth: 1120, margin: '0 auto', display: 'flex', flexDirection: 'column', gap: 16 }}>
      {/* Clean Project Header + 5 Compact Pills (Replacing 12 Rigid Admin Tabs) */}
      <div style={{ display: 'flex', alignItems: 'center', justifyContent: 'space-between', flexWrap: 'wrap', gap: 12 }}>
        <div>
          <div style={{ display: 'flex', alignItems: 'center', gap: 8 }}>
            <a className="studio-pill is-soft" style={{ height: 26, fontSize: 12 }} href={route('/projects')}>← 项目</a>
            <h1 style={{ margin: 0, fontSize: 22, letterSpacing: '-0.02em' }}>{text(project, 'name')}</h1>
          </div>
          {text(project, 'description') && (
            <p style={{ margin: '4px 0 0', fontSize: 13, color: 'var(--studio-text-2)' }}>{text(project, 'description')}</p>
          )}
        </div>

        <button
          type="button"
          className="studio-pill is-solid"
          onClick={() =>
            studio.launchAgentWithHandoff({
              personaId: 'builtin-architect',
              projectId: projectID,
              title: `${text(project, 'name')} · 架构推进`,
              sourceLabel: text(project, 'name'),
              prompt: `结合项目「${text(project, 'name')}」的活态简报与当前卡点，帮我梳理下一步最优推进方案：\n目标：${brief?.goal || text(project, 'description') || '待补充'}`,
            })
          }
        >
          <Sparkles size={13} /> 带项目背景开 Agent
        </button>
      </div>

      {/* View Pill Switcher */}
      <div style={{ display: 'flex', alignItems: 'center', gap: 6, flexWrap: 'wrap' }}>
        {ONE_PAGER_VIEWS.map((item) => {
          const Icon = item.icon;
          return (
            <button
              key={item.id}
              type="button"
              className={`studio-pill${view === item.id ? ' is-active' : ' is-soft'}`}
              onClick={() => setView(item.id)}
            >
              <Icon size={13} /> {item.label}
            </button>
          );
        })}
      </div>

      {/* One-Pager Overview */}
      {view === 'onepager' && (
        <>
          <section className="lively-card tint-blue" style={{ display: 'flex', flexDirection: 'column', gap: 12 }}>
            <div style={{ display: 'flex', justifyContent: 'space-between', alignItems: 'center', gap: 8 }}>
              <div style={{ display: 'flex', alignItems: 'center', gap: 8 }}>
                <strong style={{ fontSize: 15 }}>🧭 项目活态简报（所有 Agent 窗口共享的项目北极星）</strong>
                {brief && <span style={{ fontSize: 11.5, color: 'var(--studio-text-3)' }}>v{brief.revision}</span>}
              </div>
              {edit && (
                <button type="button" className="studio-pill is-soft" style={{ height: 28, fontSize: 12 }} onClick={() => setEditingBrief((v) => !v)}>
                  <Edit3 size={12} /> {editingBrief ? '取消编辑' : '编辑简报'}
                </button>
              )}
            </div>

            {editingBrief ? (
              <div style={{ display: 'grid', gridTemplateColumns: 'repeat(auto-fit, minmax(260px, 1fr))', gap: 10 }}>
                <label className="field" style={{ gridColumn: '1 / -1' }}>
                  <span className="label">北极星目标</span>
                  <textarea className="textarea" rows={2} value={goalDraft} onChange={(e) => setGoalDraft(e.target.value)} />
                </label>
                <label className="field">
                  <span className="label">已知约束（每行一条）</span>
                  <textarea className="textarea" rows={3} value={constraintsDraft} onChange={(e) => setConstraintsDraft(e.target.value)} />
                </label>
                <label className="field">
                  <span className="label">已拍板决策（每行一条）</span>
                  <textarea className="textarea" rows={3} value={decisionsDraft} onChange={(e) => setDecisionsDraft(e.target.value)} />
                </label>
                <label className="field">
                  <span className="label">当前卡点 / 阻塞（每行一条）</span>
                  <textarea className="textarea" rows={3} value={blockersDraft} onChange={(e) => setBlockersDraft(e.target.value)} />
                </label>
                <div style={{ gridColumn: '1 / -1', display: 'flex', justifyContent: 'flex-end', gap: 8 }}>
                  <button type="button" className="studio-pill is-soft" onClick={() => setEditingBrief(false)}>取消</button>
                  <button type="button" className="studio-pill is-solid" disabled={savingBrief} onClick={() => void saveBrief()}>
                    {savingBrief ? '保存中…' : '保存活态简报'}
                  </button>
                </div>
              </div>
            ) : (
              <div style={{ display: 'grid', gridTemplateColumns: 'repeat(auto-fit, minmax(220px, 1fr))', gap: 12 }}>
                <div className="lively-card" style={{ padding: 12 }}>
                  <div style={{ fontSize: 11.5, fontWeight: 600, color: 'var(--studio-text-3)', marginBottom: 4 }}>🎯 北极星目标</div>
                  <div style={{ fontSize: 13.5, lineHeight: 1.55 }}>{brief?.goal || text(project, 'description') || '点击右上角「编辑简报」写下核心目标。'}</div>
                </div>
                <div className="lively-card" style={{ padding: 12 }}>
                  <div style={{ fontSize: 11.5, fontWeight: 600, color: 'var(--studio-text-3)', marginBottom: 4 }}>🚧 当前卡点 ({brief?.blockers?.length ?? 0})</div>
                  {(brief?.blockers?.length ?? 0) > 0 ? (
                    <ul style={{ margin: 0, paddingLeft: 16, fontSize: 12.5 }}>
                      {brief!.blockers.map((b, i) => <li key={i}>{b}</li>)}
                    </ul>
                  ) : (
                    <div style={{ fontSize: 12.5, color: 'var(--studio-text-3)' }}>暂无记录卡点</div>
                  )}
                </div>
                <div className="lively-card" style={{ padding: 12 }}>
                  <div style={{ fontSize: 11.5, fontWeight: 600, color: 'var(--studio-text-3)', marginBottom: 4 }}>📌 约束与已定决策</div>
                  {(brief?.decisions?.length ?? 0) + (brief?.constraints?.length ?? 0) > 0 ? (
                    <ul style={{ margin: 0, paddingLeft: 16, fontSize: 12.5 }}>
                      {[...(brief?.decisions ?? []), ...(brief?.constraints ?? [])].slice(0, 4).map((d, i) => <li key={i}>{d}</li>)}
                    </ul>
                  ) : (
                    <div style={{ fontSize: 12.5, color: 'var(--studio-text-3)' }}>暂无约束或决策记录</div>
                  )}
                </div>
              </div>
            )}
          </section>

          <div style={{ display: 'grid', gridTemplateColumns: 'repeat(auto-fit, minmax(340px, 1fr))', gap: 14 }}>
            <section className="lively-card" style={{ display: 'flex', flexDirection: 'column', gap: 10 }}>
              <div style={{ display: 'flex', justifyContent: 'space-between', alignItems: 'center' }}>
                <strong style={{ fontSize: 15 }}>✅ 推进事项 ({tasks.length})</strong>
                <button type="button" className="studio-pill is-soft" style={{ height: 26, fontSize: 12 }} onClick={() => { setSubTab('tasks'); setView('work'); }}>
                  管理需求与任务
                </button>
              </div>
              {tasks.length === 0 ? (
                <p style={{ margin: 0, fontSize: 13, color: 'var(--studio-text-3)' }}>暂无任务，切到「需求与任务」创建或从会议资料提炼。</p>
              ) : (
                tasks.slice(0, 8).map((task) => (
                  <div key={task.id} className="studio-nav-item" style={{ border: '1px solid var(--studio-border)' }}>
                    <span style={{ flex: 1, fontSize: 13 }}>{text(task, 'title')}</span>
                    <span className="studio-pill is-soft" style={{ height: 22, fontSize: 11 }}>{text(task, 'status')}</span>
                  </div>
                ))
              )}
            </section>

            <div style={{ display: 'flex', flexDirection: 'column', gap: 14 }}>
              <section className="lively-card" style={{ display: 'flex', flexDirection: 'column', gap: 8 }}>
                <div style={{ display: 'flex', justifyContent: 'space-between', alignItems: 'center' }}>
                  <strong style={{ fontSize: 15 }}><MessagesSquare size={15} style={{ verticalAlign: -2 }} /> 关联 Agent 会话 ({projectSessions.length})</strong>
                  <button type="button" className="studio-pill is-soft" style={{ height: 26, fontSize: 12 }} onClick={() => navigate('/agents')}>去新建</button>
                </div>
                {projectSessions.length === 0 ? (
                  <p style={{ margin: 0, fontSize: 12.5, color: 'var(--studio-text-3)' }}>还没有归属到本项目的 Agent 会话。</p>
                ) : (
                  projectSessions.slice(0, 5).map((s) => (
                    <a key={s.id} className="studio-nav-item" style={{ border: '1px solid var(--studio-border)' }} href={route(`/agents?conversation=${s.id}`)}>
                      <span style={{ flex: 1 }}>{text(s, 'title')}</span>
                      <span style={{ fontSize: 11, color: 'var(--studio-text-3)' }}>{text(s, 'agent')}</span>
                    </a>
                  ))
                )}
              </section>

              <section className="lively-card" style={{ display: 'flex', flexDirection: 'column', gap: 8 }}>
                <div style={{ display: 'flex', justifyContent: 'space-between', alignItems: 'center' }}>
                  <strong style={{ fontSize: 15 }}>🗂️ 项目资料流 ({materials.length})</strong>
                  <button type="button" className="studio-pill is-soft" style={{ height: 26, fontSize: 12 }} onClick={() => { setSubTab('assets'); setView('materials'); }}>全部资料</button>
                </div>
                {materials.length === 0 ? (
                  <p style={{ margin: 0, fontSize: 12.5, color: 'var(--studio-text-3)' }}>暂无归属资料；录完音或从情报雷达剪藏时即可一键归入。</p>
                ) : (
                  materials.slice(0, 5).map((m) => (
                    <div key={m.id} className="studio-nav-item" style={{ border: '1px solid var(--studio-border)' }}>
                      <span style={{ flex: 1 }}>{text(m, 'title')}</span>
                      <span style={{ fontSize: 11, color: 'var(--studio-text-3)' }}>{text(m, 'kind')}</span>
                    </div>
                  ))
                )}
              </section>
            </div>
          </div>
        </>
      )}

      {view === 'work' && (
        <div style={{ display: 'flex', flexDirection: 'column', gap: 12 }}>
          <div style={{ display: 'flex', gap: 6, flexWrap: 'wrap' }}>
            {[['tasks', '任务'], ['requirements', '需求版本'], ['submissions', '客户提交与澄清'], ['materials', '材料请求'], ['scope', '范围变更']].map(([k, l]) => (
              <button key={k} type="button" className={`studio-pill${subTab === k ? ' is-active' : ' is-soft'}`} onClick={() => setSubTab(k)}>
                {l}
              </button>
            ))}
          </div>
          {subTab === 'requirements' ? <Requirements project={project} itemID={itemID} canEdit={edit} canManage={own} />
            : subTab === 'submissions' ? <Submissions project={project} itemID={itemID} canEdit={edit} />
            : subTab === 'materials' ? <Materials project={project} canEdit={edit} />
            : subTab === 'scope' ? <ScopeChanges project={project} canEdit={edit} canManage={own} />
            : <Tasks project={project} itemID={itemID} canEdit={edit} />}
        </div>
      )}

      {view === 'materials' && (
        <div style={{ display: 'flex', flexDirection: 'column', gap: 12 }}>
          <div style={{ display: 'flex', gap: 6, flexWrap: 'wrap' }}>
            {[['assets', '文件与原件'], ['conversations', '团队/客户讨论'], ['intelligence', '证据审阅与候选'], ['executions', '执行与代码关联']].map(([k, l]) => (
              <button key={k} type="button" className={`studio-pill${subTab === k ? ' is-active' : ' is-soft'}`} onClick={() => setSubTab(k)}>
                {l}
              </button>
            ))}
          </div>
          {subTab === 'conversations' ? <Conversations project={project} conversationID={itemID} canEdit={edit} />
            : subTab === 'intelligence' ? <Intelligence project={project} canEdit={edit} canManage={own} />
            : subTab === 'executions' ? <Executions project={project} canEdit={edit} canManage={own} />
            : <Assets project={project} canEdit={edit} canManage={own} />}
        </div>
      )}

      {view === 'delivery' && (
        <div style={{ display: 'flex', flexDirection: 'column', gap: 12 }}>
          <div style={{ display: 'flex', gap: 6, flexWrap: 'wrap' }}>
            {[['releases', '固定交付与验收'], ['progress', '里程碑与客户进度'], ...(own ? [['settings', '成员、客户与 AI 策略']] : [])].map(([k, l]) => (
              <button key={k} type="button" className={`studio-pill${subTab === k ? ' is-active' : ' is-soft'}`} onClick={() => setSubTab(k)}>
                {l}
              </button>
            ))}
          </div>
          {/* 里程碑、编辑项目、发布进度给客户：改版时漏掉了入口，接回旧的概览组件（F5 搬到新界面） */}
          {subTab === 'settings' && own ? <ProjectSettings project={project} />
            : subTab === 'progress' ? <Overview project={project} canManage={own} canEdit={edit} />
            : <Releases project={project} itemID={itemID} canEdit={edit} canManage={own} />}
        </div>
      )}

      {view === 'sentinel' && <RadarView projectID={projectID} />}
    </div>
  );
}

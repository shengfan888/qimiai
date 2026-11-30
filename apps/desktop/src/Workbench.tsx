import { useEffect, useRef, useState } from 'react';
import { ArrowRight, CircleCheck, FilePenLine, FileUp, FolderOpen, Inbox, LayoutDashboard, MessagesSquare, Mic, Monitor, Pause, Play, Plus, Shield, Square } from 'lucide-react';
import { AgentWorkspace } from '../../web/src/AgentWorkspace';
import { Projects, ProjectArea } from '../../web/src/Projects';
import { Notifications } from '../../../packages/workbench/src/notifications';
import { useResource, useRoute, useRuntime, route } from '../../../packages/workbench/src/runtime';
import { type Page, text } from '../../../packages/workbench/src/api';
import { agentNative, workbenchNative, type DesktopBootstrap } from '../../../packages/workbench/src/native';
import { Empty, ErrorNotice, Header, Loading, date } from '../../../packages/workbench/src/ui';
import { importMaterials, LocalMaterials, MaterialDetail, MaterialList, materialsChanged, NoteEditor, useMaterials, useNoteDraft, type Material } from './materials';

type LocalSession = { id: string; title: string; tool: string; running: boolean; archived: boolean; state: string };
type NativeStatus = { cloudConnected: boolean; capture: { available: boolean; state: string; activeSessionID?: string; pendingAssignmentID?: string; notice?: string }; pendingMaterials: number };
export function DesktopWorkbench({ bootstrap, bootstrapError }: { bootstrap: DesktopBootstrap; bootstrapError?: unknown }) {
  const url = useRoute(), parts = url.pathname.split('/').filter(Boolean);
  const [status, setStatus] = useState<NativeStatus>(), [error, setError] = useState<unknown>(), [pending, setPending] = useState(false), [notice, setNotice] = useState('');
  const [noteOpen, setNoteOpen] = useState(false), [material, setMaterial] = useState<Material>(), [navOpen, setNavOpen] = useState(false);
  const [finishedCapture, setFinishedCapture] = useState<string>(), [capturePrompt, setCapturePrompt] = useState(false);
  const [claimedCapture, setClaimedCapture] = useState<Material>();
  const lastRecording = useRef<string | undefined>(undefined), handledCaptures = useRef(new Set<string>()), claimingCapture = useRef(false), mounted = useRef(true);
  const busyPanel = useRef(false);
  busyPanel.current = noteOpen || !!material;
  useEffect(() => () => { mounted.current = false; }, []);
  const note = useNoteDraft();
  useEffect(() => {
    let alive = true, running = false;
    const refresh = async () => { if (running || document.visibilityState !== 'visible') return; running = true; try { const value = await workbenchNative<NativeStatus>('status'); if (alive) setStatus(value); } catch (value) { if (alive) setError(value); } finally { running = false; } };
    void refresh(); const timer = window.setInterval(refresh, 3000); window.addEventListener('fde-workbench-changed', refresh);
    return () => { alive = false; clearInterval(timer); window.removeEventListener('fde-workbench-changed', refresh); };
  }, []);
  useEffect(() => {
    if (!status) return;
    const current = status.capture;
    if (current.activeSessionID && ['prepared', 'recording', 'paused'].includes(current.state)) lastRecording.current = current.activeSessionID;
    const stopped = ['stopped', 'interrupted', 'sealed', 'completed'].includes(current.state);
    const candidate = current.pendingAssignmentID || (stopped ? lastRecording.current : undefined);
    if (stopped) lastRecording.current = undefined;
    if (candidate && !handledCaptures.current.has(candidate)) setFinishedCapture(candidate);
  }, [status]);
  useEffect(() => {
    if (!finishedCapture || noteOpen || material || claimedCapture || claimingCapture.current || document.visibilityState !== 'visible') return;
    claimingCapture.current = true;
    void (async () => {
      try {
        const result = await workbenchNative<{ material: Material }>('materialRead', { materialID: finishedCapture });
        if (!mounted.current || busyPanel.current || !['stopped', 'interrupted', 'sealed', 'completed'].includes(result.material.state || '')) return;
        const claim = await workbenchNative<{ claimed: boolean }>('capturePromptClaim', { materialID: finishedCapture });
        if (!mounted.current) return;
        setFinishedCapture(current => current === finishedCapture ? undefined : current);
        if (claim.claimed) { handledCaptures.current.add(finishedCapture); setClaimedCapture(result.material); materialsChanged(); }
      } catch (value) { if (mounted.current) setError(value); }
      finally { claimingCapture.current = false; }
    })();
  }, [finishedCapture, noteOpen, material, claimedCapture, status]);
  useEffect(() => {
    if (!claimedCapture || noteOpen || material) return;
    setCapturePrompt(true); setMaterial(claimedCapture); setClaimedCapture(undefined);
  }, [claimedCapture, noteOpen, material]);
  async function act(work: () => Promise<unknown>, success = '') { if (pending) return; setPending(true); setError(undefined); setNotice(''); try { await work(); if (success) setNotice(success); } catch (value) { setError(value); } finally { setPending(false); } }
  function importing(files?: File[]) { void act(async () => { const result = await importMaterials(files); if (result.items.length) { materialsChanged(); setNotice(`已将 ${result.items.length} 份资料保存在本机，可以稍后归项目。`); } }); }
  useEffect(() => {
    const quickCapture = (event: Event) => { const action = (event as CustomEvent).detail; if (action === 'note') setNoteOpen(true); else if (action === 'import') importing(); };
    window.addEventListener('fde-quick-capture', quickCapture);
    return () => window.removeEventListener('fde-quick-capture', quickCapture);
  }, [pending]);
  const activeCapture = !!status?.capture.activeSessionID && ['prepared', 'recording', 'paused'].includes(status.capture.state);
  const paused = status?.capture.state === 'paused';
  const cloud = bootstrap.cloudConnected;
  const nativeCaptureBar = (window as Window & { __FDE_NATIVE_CAPTURE_BAR__?: boolean }).__FDE_NATIVE_CAPTURE_BAR__ === true;
  const nav = [{ href: '/', label: '我的工作', icon: LayoutDashboard }, { href: '/projects', label: '项目', icon: FolderOpen }, { href: '/materials', label: '资料', icon: Inbox }, { href: '/agents', label: 'Agent', icon: MessagesSquare }];
  let page;
  if (!parts.length) page = <LocalHome note={note} openNote={() => setNoteOpen(true)} openMaterial={setMaterial} />;
  else if (parts[0] === 'agents') page = <AgentWorkspace />;
  else if (parts[0] === 'materials') page = <LocalMaterials open={setMaterial} importFiles={importing} />;
  else if (parts[0] === 'projects') page = cloud ? parts[1] && /^[0-9a-f-]{36}$/i.test(parts[1]) ? <><ProjectArea projectID={parts[1]} tab={parts[2] || 'overview'} itemID={parts[3]} />{(!parts[2] || ['overview', 'assets'].includes(parts[2])) && <ProjectLocalMaterials projectID={parts[1]} open={setMaterial} />}</> : <Projects /> : <CloudUnavailable />;
  else if (parts[0] === 'notifications') page = cloud ? <Notifications /> : <CloudUnavailable />;
  else page = <Empty title="未找到这个页面" detail="请从导航打开项目、资料或会话。" />;
  return <><a className="skip-link" href="#main" onClick={event => { event.preventDefault(); document.getElementById('main')?.focus(); }}>跳到正文</a><div className="shell desktop-shell" data-agent={parts[0] === 'agents'}>
    {parts[0] !== 'agents' && <aside className="sidebar" data-open={navOpen}><a className="workspace" href="#/"><span className="logo-mark">F</span><strong>FDE 工作台</strong></a><nav className="nav" aria-label="主导航">{nav.map(item => <a className="nav-item" key={item.href} href={route(item.href)} aria-current={(item.href === '/' ? !parts.length : url.pathname.startsWith(item.href)) ? 'page' : undefined} onClick={() => setNavOpen(false)}><item.icon className="i" /><span>{item.label}</span></a>)}</nav><div className="stack desktop-account"><button className="btn btn-ghost" disabled={pending} onClick={() => void act(() => workbenchNative('openCloud'))}><Shield className="i" /><span>云端管理</span></button><span className="text-2">{bootstrap.actor.display_name}</span><span className="hint">{cloud ? '云端账号已连接' : '本地工作 · 云端未连接'}</span></div></aside>}
    <main className="sheet" id="main" tabIndex={-1}>{(!nativeCaptureBar || activeCapture) && <div className="global-capture-bar">{!nativeCaptureBar && <div className="capture-actions" aria-label="随手采集"><button className="btn btn-ghost" disabled={pending || activeCapture} onClick={() => void act(() => workbenchNative('captureStart', { mode: 'audio' }))}><Mic className="i" />录音</button><button className="btn btn-ghost" disabled={pending || activeCapture} onClick={() => void act(() => workbenchNative('captureStart', { mode: 'screen' }))}><Monitor className="i" />录屏</button><button className="btn btn-ghost" disabled={pending} onClick={() => importing()}><FileUp className="i" />导入资料</button><button className="btn btn-ghost" disabled={!note.ready} onClick={() => setNoteOpen(true)}><FilePenLine className="i" />写资料</button></div>}{activeCapture && <div className="capture-live"><span className="badge">{paused ? '采集已暂停' : '正在采集'}</span><button className="btn btn-ghost btn-icon" aria-label={paused ? '打开录制控制以继续' : '暂停录制'} disabled={pending} onClick={() => void act(() => paused ? workbenchNative('captureStart', { mode: 'audio' }) : workbenchNative('capturePause'))}>{paused ? <Play className="i" /> : <Pause className="i" />}</button><button className="btn btn-ghost" disabled={pending} onClick={() => void act(() => workbenchNative('captureMark'), '已加入录制标记。')}><Plus className="i" />标记</button><button className="btn" disabled={pending} onClick={() => void act(() => workbenchNative('captureStop'), '已请求停止，封存后的资料会出现在待整理中。')}><Square className="i" />停止</button></div>}</div>}
      <div className="sheet-scroll"><div className="topbar"><button className="btn btn-ghost" data-menu aria-label="切换导航" aria-expanded={navOpen} onClick={() => setNavOpen(!navOpen)}>导航</button><span className="text-2">本地工作台</span>{parts[0] === 'agents' && <nav className="row" aria-label="模块导航">{nav.map(item => <a className="btn btn-ghost btn-sm" key={item.href} href={route(item.href)} aria-current={(item.href === '/agents') ? 'page' : undefined}><item.icon className="i" />{item.label}</a>)}</nav>}<span className="grow" /><span className="badge">本机可用</span><span className="badge">{cloud ? '云端账号已连接' : '云端未连接'}</span>{(status?.pendingMaterials || 0) > 0 && <a className="btn btn-ghost btn-sm" href="#/materials">{status!.pendingMaterials} 项待同步</a>}<a className="btn btn-ghost btn-sm" href="#/notifications">通知</a></div><div className="page"><ErrorNotice error={error || bootstrapError} />{notice && <p className="alert" role="status">{notice}</p>}{status?.capture.notice && <p className="hint">{status.capture.notice}</p>}{page}</div></div>
    </main>
  </div>{noteOpen && <NoteEditor state={note} onClose={() => setNoteOpen(false)} />}{material && <MaterialDetail key={material.id} item={material} afterCapture={capturePrompt} onClose={() => { setMaterial(undefined); setCapturePrompt(false); }} edit={draft => { note.update(draft); setMaterial(undefined); setCapturePrompt(false); setNoteOpen(true); }} />}</>;
}
function ProjectLocalMaterials({ projectID, open }: { projectID: string; open: (item: Material) => void }) {
  const project = useResource(`/v1/projects/${projectID}`), materials = useMaterials();
  if (!project.data || project.error) return null;
  const items = materials.items.filter(item => item.projectID === projectID);
  if (!items.length && !materials.error) return null;
  return <section className="stack form-section"><div><h2 className="form-section-title">我的项目资料 <span className="badge">私有</span></h2><p className="form-section-desc">这里的本地资料与采集仅归属当前账号，没有分享给其他项目成员。</p></div><div className="stack"><ErrorNotice error={materials.error} retry={() => void materials.refresh()} /><MaterialList items={items} open={open} /></div></section>;
}
function CloudUnavailable() { return <Empty title="云端尚未连接" detail="完成 Mac 账号与设备连接后，可读取项目和协作数据。本机 Agent、采集与资料仍可继续使用。" />; }
function LocalHome({ note, openNote, openMaterial }: { note: ReturnType<typeof useNoteDraft>; openNote: () => void; openMaterial: (item: Material) => void }) {
  const { actor, cloudConnected } = useRuntime(), materials = useMaterials();
  const notices = useResource<Page>('/v1/notifications?unread_only=true&limit=5'), projects = useResource<Page>('/v1/projects?limit=4');
  const [sessions, setSessions] = useState<LocalSession[]>([]), [error, setError] = useState<unknown>();
  useEffect(() => { let alive = true; void agentNative<{ items: LocalSession[] }>('list').then(value => { if (alive) setSessions(value.items.filter(item => !item.archived).slice(0, 4)); }).catch(value => { if (alive) setError(value); }); return () => { alive = false; }; }, []);
  const needing = sessions.filter(item => item.state === 'waiting_for_person');
  return <><Header title="我的工作" description={`${actor.display_name}，继续手头的事，资料归属可以稍后整理。`} /><ErrorNotice error={materials.error || error} />
    <div className="home-flow"><section className="home-continue card"><div className="stack grow"><h2 className="form-section-title">{note.draft.text ? note.draft.title || note.draft.text.split('\n')[0].slice(0, 60) : '随手留下一条想法'}</h2><p className="text-2">{note.draft.text ? '本机文稿草稿，可以接着编辑。' : '录音、录屏、导入和写资料始终在上方。'}</p></div><button className="btn btn-primary" disabled={!note.ready} onClick={openNote}>{note.draft.text ? '继续编辑' : '写下第一条'}<ArrowRight className="i" /></button></section>
      <div className="grid" data-detail><section className="stack"><div className="row"><h2 className="form-section-title">继续会话</h2><span className="grow" /><a className="btn btn-ghost" href="#/agents">所有会话</a></div>{sessions.length ? <div className="list">{sessions.map(session => <a className="list-row" key={session.id} href={route(`/agents?conversation=${session.id}`)}><MessagesSquare className="i text-3" /><span className="grow"><strong className="list-title">{session.title}</strong><span className="list-desc">{session.tool} · {session.running ? '运行中' : session.state === 'interrupted' ? '已中断，历史保留' : '可继续'}</span></span><ArrowRight className="i" /></a>)}</div> : <Empty title="从一个任务开始" detail="五种工具的当前与历史会话共同保留在 Agent 中。" action={<a className="btn" href="#/agents">打开 Agent</a>} />}</section>
      <section className="stack"><h2 className="form-section-title">需要你处理</h2>{needing.map(session => <a className="list-row" key={session.id} href={route(`/agents?conversation=${session.id}`)}><CircleCheck className="i" />{session.title}<span className="badge">等待回复</span></a>)}{cloudConnected && <ErrorNotice error={notices.error} />}{notices.data?.items.map(item => <a className="list-row" key={item.id} href="#/notifications"><CircleCheck className="i text-3" /><span className="grow"><strong className="list-title">{text(item, 'text')}</strong><span className="list-desc">{date(item.occurred_at)}</span></span></a>)}{!needing.length && !notices.data?.items.length && <p className="hint">{cloudConnected ? '当前没有已加载的待处理事项。' : '云端未连接；本机待回复会话会显示在这里。'}</p>}</section></div>
      <section className="stack"><div className="row"><h2 className="form-section-title">最近资料</h2><span className="grow" /><a className="btn btn-ghost" href="#/materials">全部资料</a></div>{materials.loading ? <Loading /> : <MaterialList items={materials.items.slice(0, 5)} open={openMaterial} />}</section>
      <section className="stack"><div className="row"><h2 className="form-section-title">项目</h2><span className="grow" /><a className="btn btn-ghost" href="#/projects">全部项目</a></div>{cloudConnected ? <><ErrorNotice error={projects.error} />{projects.isPending ? <Loading /> : projects.data?.items.length ? <div className="home-projects">{projects.data.items.map(project => <a className="list-row" key={project.id} href={route(`/projects/${project.id}`)}><FolderOpen className="i text-3" />{text(project, 'name')}</a>)}</div> : <p className="hint">当前没有可访问的项目。</p>}</> : <p className="hint">云端未连接。资料可以先保存在本机，之后再归项目。</p>}</section>
    </div></>;
}

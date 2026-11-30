import { randomUUID } from '../../../packages/workbench/src/uuid';
import { useEffect, useRef, useState } from 'react';
import ReactMarkdown from 'react-markdown';
import { Archive, ArrowUp, Copy, Folder, FolderOpen, Globe, MessageSquare, Mic, Paperclip, Plus, RefreshCw, Search, Settings2, Square, X } from 'lucide-react';
import { agentNative as native, hasNativeBridge, readPreference, writePreference } from '../../../packages/workbench/src/native';
import { text } from '../../../packages/workbench/src/api';
import { navigate, route, useCollection, useRoute, useRuntime } from '../../../packages/workbench/src/runtime';
import { Dialog, ErrorNotice, Header, Status } from '../../../packages/workbench/src/ui';
import { AGENT_FRAMEWORKS, BUILTIN_ROLES, frameworkFor, readPersonalRoles, speechRecognition, type AgentTool, type RolePreset, type SpeechRecognitionHandle } from './agent-config';
import './AgentWorkspace.css';

type Conversation = {
  id: string; title: string; tool: string; workspace: string; projectID?: string;
  runIDs: string[]; archived: boolean; state: string; running: boolean; structured: boolean;
  roleName?: string; instructions?: string;
  options?: { model: string; effort: string; fullAccess: boolean };
};
type Message = { id: string; role: string; text: string };
type Attachment = { id: string; name: string; path: string };
type ConversationDetail = { conversation: Conversation; messages: Message[]; attachments: Attachment[] };
type ComposerDraft = { text: string; attachments: Attachment[] };
type WorkspaceFile = { name: string; path: string; directory: boolean };
const bridge = () => hasNativeBridge('agentSession');
const macRequired = () => new Error('请在 Mac 工作台中选择本机目录并创建会话。当前任务与角色可以继续保留。');
type Capabilities = { tool: string; installed: boolean; canRun?: boolean; model?: { value?: string; source: string }; effort?: { value?: string; source: string }; models: { id: string; name: string; efforts?: string[]; defaultEffort?: string }[]; efforts?: string[]; canSelectModel: boolean; canSelectEffort: boolean; permissions: boolean; notice?: string };
const customModelValue = '__fde_custom_model__';
const effortNames: Record<string, string> = { off: '关闭', none: '无', minimal: '最低', low: '低', medium: '标准', high: '高', xhigh: '很高', max: '最高' };
const effortLabel = (value: string) => effortNames[value] ? `${effortNames[value]} · ${value}` : value;
function configurationSource(source?: string) {
  const names: Record<string, string> = {
    'claude-user-settings': '用户 settings.json', 'claude-project-settings': '项目 .claude/settings.json',
    'claude-local-settings': '项目 .claude/settings.local.json', 'claude-environment': '本机环境配置',
    'codex-config-read': 'Codex 合并后的配置', 'codex-user-config': '用户 config.toml',
    'codex-profile-config': 'Codex 配置档', conversation: '此会话',
    'pi-user-settings': '用户 Pi 配置', 'pi-project-settings': '项目 .pi/settings.json',
    'antigravity-user-settings': 'Antigravity 配置', 'dsh-user-settings': 'DSH settings.yaml',
  };
  return source ? names[source] || '本机 CLI 配置' : '本机 CLI 配置';
}
function stored(key: string) { try { return sessionStorage.getItem(key) || ''; } catch { return ''; } }
function readAttachments(key: string): Attachment[] {
  try {
    const value: unknown = JSON.parse(stored(key) || '[]');
    return Array.isArray(value) ? value.filter((item): item is Attachment => !!item && typeof item === 'object'
      && typeof item.id === 'string' && typeof item.name === 'string' && typeof item.path === 'string').slice(0, 20) : [];
  } catch { return []; }
}

export function AgentWorkspace() {
  const { actor, api, desktop, cloudConnected } = useRuntime();
  const url = useRoute(), connected = !!bridge();
  const scope = `${api.base}:${actor.id}`;
  const draftKey = (id: string) => desktop ? `agent-draft:${id}` : `fde-agent-draft:${scope}:${id}`;
  const activeKey = desktop ? 'agent-active' : `fde-agent-active:${scope}`, rolesKey = desktop ? 'agent-roles' : `fde-agent-roles:${scope}`;
  const projects = useCollection('/v1/projects'), history = useCollection('/v1/agent-history');
  const [sessions, setSessions] = useState<Conversation[]>([]);
  const [selected, setSelected] = useState<string | undefined>(() => url.searchParams.get('conversation') || stored(activeKey) || undefined);
  const [detail, setDetail] = useState<ConversationDetail>();
  const [query, setQuery] = useState(''), [archived, setArchived] = useState(false);
  const [error, setError] = useState<unknown>(), [pendingCount, setPendingCount] = useState(0);
  const [mode, setMode] = useState<'create' | 'settings' | 'rename'>();
  const [title, setTitle] = useState(''), [tool, setTool] = useState<AgentTool>('claude');
  const [model, setModel] = useState(''), [effort, setEffort] = useState(''), [fullAccess, setFullAccess] = useState(true);
  const [manualModel, setManualModel] = useState(false), [capabilityRefresh, setCapabilityRefresh] = useState(0);
  const [projectID, setProjectID] = useState(''), [directoryName, setDirectoryName] = useState('');
  const [workspace, setWorkspace] = useState<{ token: string; path: string }>();
  const [draft, setDraft] = useState(''), [attachments, setAttachments] = useState<Attachment[]>([]);
  const [initialTask, setInitialTask] = useState(() => stored(draftKey('new')));
  const [roleID, setRoleID] = useState('general'), [roleName, setRoleName] = useState('通用'), [instructions, setInstructions] = useState('');
  const [personalRoles, setPersonalRoles] = useState<RolePreset[]>(() => readPersonalRoles(rolesKey));
  const [presetNotice, setPresetNotice] = useState('');
  const [files, setFiles] = useState<WorkspaceFile[]>(), [filePath, setFilePath] = useState('');
  const [preview, setPreview] = useState<{ path: string; text: string }>(), [browserURL, setBrowserURL] = useState('http://localhost:3000');
  const current = useRef(selected), drafts = useRef(new Map<string, ComposerDraft>()), mounted = useRef(true);
  const fileRequest = useRef(0), readRequest = useRef(0), detailRequest = useRef(0), sessionsRequest = useRef(0);
  const configurationTarget = useRef<string | undefined>(undefined), configurationVersion = useRef(0), initialTaskRef = useRef(initialTask);
  current.current = selected; initialTaskRef.current = initialTask;
  const pending = pendingCount > 0;
  const ownProjects = projects.data?.pages.flatMap(page => page.items) || [];
  const projectName = (id?: string) => String(ownProjects.find(project => project.id === id)?.name || (id ? '项目会话' : '未归项目'));
  const runs = history.data?.pages.flatMap(page => page.items) || [];
  const active = detail && detail.conversation.id === selected ? detail.conversation : undefined;
  const framework = frameworkFor(tool) || AGENT_FRAMEWORKS[0];
  const [capability, setCapability] = useState<Capabilities>();
  const [capabilityError, setCapabilityError] = useState<unknown>();
  const draftVersions = useRef(new Map<string, number>());
  const selectedModel = capability?.models.find(item => item.id === (model || capability.model?.value));
  const availableEfforts = selectedModel?.efforts ?? capability?.efforts ?? [];
  const customModel = manualModel || !!(model && capability && !capability.models.some(item => item.id === model));
  const invalidEffort = !!(effort && capability?.canSelectEffort && availableEfforts.length && !availableEfforts.includes(effort));
  const activeCapability = frameworkFor(active?.tool || '');
  const canSend = !!(connected && active?.structured && !active.running && !active.archived);

  function composer(id: string): ComposerDraft {
    const cached = drafts.current.get(id);
    if (cached) return cached;
    const value = { text: stored(draftKey(id)), attachments: readAttachments(`${draftKey(id)}:attachments`) };
    drafts.current.set(id, value); return value;
  }
  function saveComposer(id: string, value: ComposerDraft) {
    drafts.current.set(id, value);
    draftVersions.current.set(id, (draftVersions.current.get(id) || 0) + 1);
    if (desktop) void writePreference(draftKey(id), value).catch(setError);
    try {
      if (desktop) { if (mounted.current && current.current === id) { setDraft(value.text); setAttachments(value.attachments); } return; }
      sessionStorage.setItem(draftKey(id), value.text);
      sessionStorage.setItem(`${draftKey(id)}:attachments`, JSON.stringify(value.attachments));
    } catch { /* In-memory state remains scoped to this conversation. */ }
    if (mounted.current && current.current === id) { setDraft(value.text); setAttachments(value.attachments); }
  }
  function updateDraft(value: string) {
    const id = current.current; if (id) saveComposer(id, { ...composer(id), text: value });
  }
  function updateInitialTask(value: string) {
    initialTaskRef.current = value; setInitialTask(value);
    if (desktop) { void writePreference(draftKey('new'), value).catch(setError); return; }
    try { sessionStorage.setItem(draftKey('new'), value); } catch { /* Preserve the visible draft. */ }
  }
  useEffect(() => {
    mounted.current = true;
    return () => { mounted.current = false; fileRequest.current++; readRequest.current++; detailRequest.current++; sessionsRequest.current++; };
  }, []);
  useEffect(() => {
    const value = selected ? composer(selected) : { text: '', attachments: [] };
    setDraft(value.text); setAttachments(value.attachments); setFiles(undefined); setPreview(undefined);
    fileRequest.current++; readRequest.current++;
    if (desktop) {
      if (selected) {
        void writePreference(activeKey, selected).catch(setError);
        const version = draftVersions.current.get(selected) || 0;
        void readPreference<ComposerDraft>(draftKey(selected)).then(saved => {
          if (!saved || !mounted.current || current.current !== selected || version !== (draftVersions.current.get(selected) || 0)) return;
          if (typeof saved.text !== 'string' || !Array.isArray(saved.attachments)) return;
          drafts.current.set(selected, saved); setDraft(saved.text); setAttachments(saved.attachments);
        }).catch(setError);
      }
      return;
    }
    try { if (selected) sessionStorage.setItem(activeKey, selected); else sessionStorage.removeItem(activeKey); } catch { /* Selection remains in memory. */ }
  }, [selected, scope]);
  useEffect(() => {
    const id = url.searchParams.get('conversation');
    if (id && id !== current.current) select(id, false);
  }, [url.search]);
  useEffect(() => {
    if (!desktop) return;
    let alive = true;
    void Promise.all([readPreference<string>(draftKey('new')), readPreference<RolePreset[]>(rolesKey), readPreference<string>(activeKey)]).then(([savedTask, savedRoles, savedActive]) => {
      if (!alive) return;
      if (typeof savedTask === 'string' && !initialTaskRef.current) { initialTaskRef.current = savedTask; setInitialTask(savedTask); }
      if (Array.isArray(savedRoles)) setPersonalRoles(savedRoles.filter(item => typeof item?.id === 'string' && item.id.startsWith('personal-') && typeof item.name === 'string' && typeof item.instructions === 'string').slice(0, 8));
      if (typeof savedActive === 'string' && !current.current && !url.searchParams.get('conversation')) select(savedActive, false);
    }).catch(setError);
    return () => { alive = false; };
  }, [desktop, scope]);
  useEffect(() => {
    setCapability(undefined); setCapabilityError(undefined);
    if (!connected || mode !== 'create' && mode !== 'settings') return;
    let alive = true;
    void native<Capabilities>('capabilities', { tool, ...(mode === 'settings' ? { conversationID: configurationTarget.current } : workspace ? { workspaceToken: workspace.token } : {}) }).then(value => { if (alive) setCapability(value); }).catch(value => { if (alive) setCapabilityError(value); });
    return () => { alive = false; };
  }, [tool, workspace?.token, mode, connected, capabilityRefresh]);
  async function refresh(id = current.current) {
    if (!connected) return;
    const listVersion = ++sessionsRequest.current;
    const result = await native<{ items: Conversation[] }>('list');
    if (!mounted.current || listVersion !== sessionsRequest.current) return;
    setSessions(result.items);
    if (id && current.current === id) {
      const version = ++detailRequest.current;
      const value = await native<ConversationDetail>('read', { conversationID: id });
      if (mounted.current && current.current === id && version === detailRequest.current) setDetail(value);
    }
  }
  useEffect(() => {
    let alive = true, timer: ReturnType<typeof setTimeout>;
    const poll = async () => {
      try { if (document.visibilityState === 'visible') await refresh(); } catch (value) { if (alive) setError(value); }
      if (alive) timer = setTimeout(poll, 2000);
    };
    if (connected) void poll();
    return () => { alive = false; clearTimeout(timer); };
  }, [connected, actor.id]);
  async function act(work: () => Promise<void>) {
    setPendingCount(count => count + 1); setError(undefined);
    try { await work(); } catch (value) { if (mounted.current) setError(value); }
    finally { if (mounted.current) setPendingCount(count => Math.max(0, count - 1)); }
  }
  function select(id?: string, updateURL = true) {
    current.current = id; detailRequest.current++; fileRequest.current++; readRequest.current++;
    setSelected(id); setDetail(undefined); setFiles(undefined); setPreview(undefined);
    const value = id ? composer(id) : { text: '', attachments: [] };
    setDraft(value.text); setAttachments(value.attachments);
    if (updateURL) navigate(id ? `/agents?conversation=${encodeURIComponent(id)}` : '/agents');
    if (id) void act(() => refresh(id));
  }
  function openCreate() {
    configurationVersion.current++; configurationTarget.current = undefined;
    setError(undefined); setPresetNotice(''); setMode('create'); setTitle(''); setWorkspace(undefined);
  }
  function settings() {
    if (!active) return;
    configurationVersion.current++; configurationTarget.current = active.id;
    setTool((frameworkFor(active.tool)?.id || 'claude')); setModel(active.options?.model || '');
    setManualModel(false);
    setWorkspace(undefined); setEffort(active.options?.effort || ''); setFullAccess(active.options?.fullAccess ?? true);
    setProjectID(active.projectID || ''); setRoleName(active.roleName || '通用'); setInstructions(active.instructions || '');
    setRoleID(''); setPresetNotice(''); setError(undefined); setMode('settings');
  }
  async function send() {
    const id = current.current; if (!id || !canSend) return;
    const sent = composer(id); if (!sent.text.trim()) return;
    await native('send', { conversationID: id, text: sent.text, attachmentIDs: sent.attachments.map(file => file.id) });
    if (!mounted.current) return;
    const latest = composer(id), sentIDs = new Set(sent.attachments.map(file => file.id));
    saveComposer(id, { text: latest.text === sent.text ? '' : latest.text, attachments: latest.attachments.filter(file => !sentIDs.has(file.id)) });
    await refresh(current.current);
  }
  function retainAttachments(id: string, added: Attachment[]) {
    const saved = composer(id), combined = new Map([...saved.attachments, ...added].map(file => [file.id, file]));
    saveComposer(id, { ...saved, attachments: [...combined.values()].slice(0, 20) });
    if (combined.size > 20) setError(new Error('每条消息最多 20 个附件。已加入可容纳的文件，其余文件未加入待发送消息。'));
  }
  async function chooseFiles() {
    const id = current.current; if (!id) return;
    const result = await native<{ items: Attachment[] }>('chooseFiles', { conversationID: id });
    if (mounted.current) retainAttachments(id, result.items);
  }
  async function addFiles(list: File[]) {
    const id = current.current; if (!id || !list.length) return;
    if (list.length + composer(id).attachments.length > 20 || list.reduce((sum, file) => sum + file.size, 0) > 10 * 1024 * 1024)
      throw new Error('每条消息最多 20 个附件，每次拖入的文件合计不超过 10 MB。');
    const encoded = await Promise.all(list.map(file => new Promise<{ name: string; data: string }>((resolve, reject) => {
      const reader = new FileReader(); reader.onerror = () => reject(new Error(`无法读取 ${file.name}`));
      reader.onload = () => resolve({ name: file.name, data: String(reader.result).split(',')[1] }); reader.readAsDataURL(file);
    })));
    const result = await native<{ items: Attachment[] }>('attachFiles', { conversationID: id, files: encoded });
    if (mounted.current) retainAttachments(id, result.items);
  }
  async function listFiles(path = '') {
    const id = current.current; if (!id) return;
    const version = ++fileRequest.current; readRequest.current++;
    const result = await native<{ items: WorkspaceFile[] }>('listFiles', { conversationID: id, path });
    if (mounted.current && current.current === id && version === fileRequest.current) { setFiles(result.items); setFilePath(path); setPreview(undefined); }
  }
  async function readFile(path: string) {
    const id = current.current; if (!id) return;
    const version = ++readRequest.current;
    const result = await native<{ path: string; text: string }>('readFile', { conversationID: id, path });
    if (mounted.current && current.current === id && version === readRequest.current) setPreview(result);
  }
  function selectRole(id: string) {
    const preset = [...BUILTIN_ROLES, ...personalRoles].find(item => item.id === id);
    if (!preset) return; setRoleID(id); setRoleName(preset.name); setInstructions(preset.instructions); setPresetNotice('');
  }
  async function saveRole() {
    try {
      const name = roleName.trim(); if (!name) throw new Error('先为这个角色填写名称。');
      const existing = personalRoles.find(item => item.id === roleID);
      if (!existing && personalRoles.length >= 8) throw new Error('已保存 8 个个人角色。选择已有的个人角色后，可以编辑并更新。');
      const preset = { id: existing?.id || `personal-${randomUUID()}`, name, instructions };
      const next = [...personalRoles.filter(item => item.id !== preset.id), preset];
      if (desktop) await writePreference(rolesKey, next); else localStorage.setItem(rolesKey, JSON.stringify(next));
      setPersonalRoles(next); setRoleID(preset.id); setPresetNotice(desktop ? '已保存到本机个人角色' : '已保存为本账号在此浏览器中的个人角色');
    } catch (value) { setError(value); }
  }
  async function saveConfiguration() {
    if (!connected) throw macRequired();
    const version = configurationVersion.current;
    if (mode !== 'rename' && !capability) throw new Error('请等待工作区配置读取完成后重试。');
    if (mode !== 'rename' && capability?.canRun === false) throw new Error(capability.notice || '这个版本的 CLI 暂不支持工作台会话，请使用本地终端。');
    if (mode !== 'rename' && manualModel && !model.trim()) throw new Error('请填写模型 ID，或切回继承本机配置。');
    if (mode !== 'rename' && invalidEffort) throw new Error('请为这个模型重新选择推理强度，或继承本机配置。');
    const supportedOptions = { model: model.trim(), effort, ...(capability?.permissions ? { fullAccess } : {}) };
    if (mode === 'rename') {
      await native('rename', { conversationID: configurationTarget.current, title });
    } else if (mode === 'settings') {
      await native('configure', { conversationID: configurationTarget.current, ...supportedOptions, roleName: roleName.trim(), instructions, projectID });
    } else {
      if (!workspace) throw new Error('请先在 Mac 选择工作区。');
      const firstTask = initialTaskRef.current;
      const value = await native<Conversation>('create', { title: title.trim() || firstTask.trim().split('\n')[0].slice(0, 80) || '新会话',
        tool, ...supportedOptions, workspaceToken: workspace.token, roleName: roleName.trim(), instructions, ...(projectID ? { projectID } : {}) });
      if (!mounted.current) return;
      // Creating a window never sends its task. Preserve it for an explicit Send.
      saveComposer(value.id, { text: firstTask, attachments: [] });
      if (initialTaskRef.current === firstTask) updateInitialTask('');
      if (version === configurationVersion.current) select(value.id);
    }
    if (mounted.current && version === configurationVersion.current) setMode(undefined);
    await refresh(current.current);
  }
  const groups = new Map<string, Conversation[]>();
  for (const item of sessions.filter(item => item.archived === archived && `${item.title} ${item.workspace} ${item.tool}`.toLowerCase().includes(query.toLowerCase()))) {
    const key = item.projectID || ''; groups.set(key, [...(groups.get(key) || []), item]);
  }
  return <>
    <Header title="Agent" description="一个地方继续所有会话，按项目整理。切换页面保留执行，历史默认保留。"
      actions={<>{connected && <button className="btn" disabled={pending} onClick={() => void act(async () => { await native('newWindow'); })}><Copy className="i" />新窗口</button>}<button className="btn btn-primary" disabled={pending} onClick={openCreate}><Plus className="i" />新会话</button></>} />
    <ErrorNotice error={error || projects.error || history.error} />
    {desktop && cloudConnected === false && <p className="hint">云端未连接。本机会话、草稿和工作区文件仍可继续使用。</p>}
    {!connected && <p className="alert alert-info">网页可准备任务、选择框架和保存个人角色。本机 CLI 会话与工作区由 Mac 工作台执行。</p>}
    <div className="agent-layout">
      <aside className="agent-directory" aria-label="所有 Agent 会话">
        <label className="field"><span className="label">查找会话</span><div className="agent-search"><Search className="i" /><input className="input" value={query} onChange={event => setQuery(event.target.value)} placeholder="标题、目录或框架" /></div></label>
        <button className="btn btn-ghost" onClick={() => setArchived(!archived)}><Archive className="i" />{archived ? '返回会话' : '查看归档'}</button>
        {Array.from(groups).map(([id, items]) => <section key={id || 'unassigned'}><h2 className="agent-group-title">{projectName(id)}</h2>{items.map(item => <button className={`agent-session ${item.id === selected ? 'is-active' : ''}`} aria-current={item.id === selected ? 'true' : undefined} key={item.id} onClick={() => select(item.id)}><span>{item.title}</span><small>{frameworkFor(item.tool)?.name || item.tool} · {item.running ? '运行中' : item.state === 'interrupted' ? '已中断 · 历史保留' : '可继续'}</small></button>)}</section>)}
        {!groups.size && <p className="agent-muted">{query ? '没有匹配的会话。' : connected ? archived ? '暂时没有归档会话。' : '从一个任务开始，各框架的会话都保留在这里。' : '连接 Mac 后显示本机会话。'}</p>}
        {!archived && runs.length > 0 && <section><h2 className="agent-group-title">项目执行记录</h2>{runs.filter(run => `${run.branch} ${run.agent}`.toLowerCase().includes(query.toLowerCase())).map(run => <a className="agent-session" key={run.id} href={route(`/projects/${run.project_id}/executions?run=${run.id}`)}><span>{text(run, 'branch')}</span><small>{projectName(String(run.project_id))} · {text(run, 'agent')} · <Status value={run.state} /></small></a>)}{history.hasNextPage && <button className="btn btn-ghost" disabled={history.isFetchingNextPage} onClick={() => void history.fetchNextPage()}>更多执行记录</button>}</section>}
      </aside>
      <section className="agent-conversation" aria-label="会话内容"
        onDragOver={event => { if (canSend && !pending) event.preventDefault(); }}
        onDrop={event => { event.preventDefault(); if (canSend && !pending) void act(() => addFiles(Array.from(event.dataTransfer.files))); }}>
        {active && detail ? <>
          <div className="agent-toolbar"><div className="grow"><strong>{active.title}</strong><p className="agent-muted">{activeCapability?.name || active.tool} · {active.roleName || '通用'} · {active.workspace}</p></div>
            <button className="btn btn-ghost" disabled={pending} onClick={() => { configurationVersion.current++; configurationTarget.current = active.id; setTitle(active.title); setMode('rename'); setError(undefined); }}>重命名</button>
            <button className="btn btn-ghost" disabled={!active.structured || active.running || pending} aria-label="会话设置" onClick={settings}><Settings2 className="i" /></button>
            <button className="btn btn-ghost" disabled={pending} onClick={() => void act(async () => { const id = active.id; await native('archive', { conversationID: id, archived: !active.archived }); await refresh(); })}>{active.archived ? '恢复' : '归档'}</button>
            <button className="btn btn-ghost btn-icon" aria-label="收起会话，保留执行" onClick={() => select(undefined)}><X className="i" /></button>
          </div>
          {!active.structured && <p className="alert alert-info">这是终端会话，输出在 Mac 终端历史中保留。需要聊天布局时，可新建一个会话。</p>}
          <div className="agent-chat-body"><nav className="agent-nodes" aria-label="消息快速定位">{detail.messages.filter(message => message.role === 'user').map((message, index) => <button className="btn btn-ghost" key={message.id} title={message.text.slice(0, 100)} aria-label={`定位第 ${index + 1} 条消息：${message.text.slice(0, 24)}`} onClick={() => document.getElementById(`message-${message.id}`)?.scrollIntoView({ block: 'start', behavior: 'instant' })}>{index + 1}</button>)}</nav>
            <div className="agent-messages">{!detail.messages.length && <div className="agent-empty"><MessageSquare className="i" /><h2>任务已准备好</h2><p>可添加文件、继续修改，点击发送后才开始执行。</p></div>}
              {detail.messages.map(message => <article id={`message-${message.id}`} key={message.id} className={`agent-message role-${message.role}`}><small>{message.role === 'user' ? '你' : message.role === 'tool' ? '工具活动' : message.role === 'error' ? '执行提示' : activeCapability?.name || active.tool}</small>{message.role === 'tool' ? <details><summary>{message.text.split('\n')[0].slice(0, 120)}</summary><pre>{message.text}</pre></details> : <ReactMarkdown>{message.text}</ReactMarkdown>}</article>)}
              {active.running && <p role="status" className="agent-muted">正在执行，切换页面不会结束会话…</p>}
            </div>
          </div>
          {active.structured && <div className="agent-composer"><div className="agent-toolbar">
            <button className="btn btn-ghost" disabled={!canSend || pending || attachments.length >= 20} onClick={() => void act(chooseFiles)}><Paperclip className="i" />添加文件</button>
            <button className="btn btn-ghost" disabled={pending} onClick={() => void act(() => listFiles())}><FolderOpen className="i" />工作区文件</button>
            <DictationButton target={active.id} disabled={!canSend || pending} onText={value => { const saved = composer(active.id); saveComposer(active.id, { ...saved, text: `${saved.text}${saved.text ? '\n' : ''}${value}` }); }} onError={setError} />
            <button className="btn btn-ghost btn-sm" aria-label="调整模型与推理强度" disabled={pending || active.running} onClick={settings}><Settings2 className="i" />{active.options?.model || '继承本机模型'} · {active.options?.effort ? effortLabel(active.options.effort) : '继承本机强度'}</button><span className="agent-muted">{activeCapability?.permissions ? active.options?.fullAccess ? '完全访问' : '受限模式' : 'Pi 工具权限'}</span>
          </div>
            {!!attachments.length && <div className="agent-attachments">{attachments.map(file => <button className="btn btn-sm" key={file.id} disabled={pending} aria-label={`移除待发送附件 ${file.name}`} onClick={() => saveComposer(active.id, { ...composer(active.id), attachments: composer(active.id).attachments.filter(item => item.id !== file.id) })}>{file.name}<X className="i" /></button>)}</div>}
            <label className="field"><span className="sr-only">发送消息</span><textarea aria-label="发送消息" className="textarea" value={draft} disabled={!canSend || pending} maxLength={24000} placeholder="描述任务，或拖入文件。Enter 发送，Shift+Enter 换行。" rows={4} onChange={event => updateDraft(event.target.value)} onKeyDown={event => { if (event.key === 'Enter' && !event.shiftKey && !event.nativeEvent.isComposing && event.nativeEvent.keyCode !== 229 && canSend && !pending) { event.preventDefault(); void act(send); } }} /></label>
            <div className="agent-toolbar"><span className="agent-muted">待发送文字与附件随会话保留；文件在本机工作区中。</span><span className="grow" />{active.running ? <button className="btn" disabled={pending} onClick={() => void act(async () => { await native('stop', { conversationID: active.id }); await refresh(); })}><Square className="i" />停止本轮</button> : <button className="btn btn-primary" disabled={!canSend || !draft.trim() || pending} onClick={() => void act(send)}><ArrowUp className="i" />发送</button>}</div>
          </div>}
        </> : <div className="agent-empty"><MessageSquare className="i" /><h2>{selected && connected ? '正在打开会话' : '今天想完成什么？'}</h2><p>左侧继续已有会话，也可以选择一个框架开始。角色只是你给 Agent 的工作说明。</p>{!(selected && connected) && <button className="btn" onClick={openCreate}>准备新任务</button>}</div>}
      </section>
    </div>
    {mode && <Dialog title={mode === 'create' ? '新会话' : mode === 'rename' ? '重命名会话' : '会话设置'} wide={mode !== 'rename'} onClose={() => { configurationVersion.current++; setMode(undefined); }}>
      <form className="agent-setup stack" onKeyDown={event => { if (event.key === 'Enter' && event.nativeEvent.isComposing) event.preventDefault(); }} onSubmit={event => { event.preventDefault(); if (!pending) void act(saveConfiguration); }}>
        {mode === 'create' && <>
          <label className="field"><span className="label">这次想做什么？</span><textarea aria-label="这次想做什么？" className="textarea agent-first-task" autoFocus rows={3} maxLength={24000} value={initialTask} onChange={event => updateInitialTask(event.target.value)} placeholder="描述任务、贴入材料，或先选一个职能角色…" disabled={pending} /></label>
          <div className="row between"><span className="hint">创建后留在编辑区，由你点击发送。附件可在创建后拖入。</span><DictationButton target="new-task" disabled={pending} onText={value => updateInitialTask(`${initialTaskRef.current}${initialTaskRef.current ? '\n' : ''}${value}`)} onError={setError} /></div>
          <fieldset className="agent-framework-field"><legend className="label">选择框架</legend><div className="agent-frameworks">{AGENT_FRAMEWORKS.map(framework => <button type="button" className="btn" aria-pressed={tool === framework.id} disabled={pending} key={framework.id} onClick={() => { setTool(framework.id); setModel(''); setEffort(''); setManualModel(false); }}>{framework.name}</button>)}</div></fieldset>
        </>}
        {mode === 'rename' ? <label className="field"><span className="label">会话名称</span><input className="input" autoFocus maxLength={120} required value={title} onChange={event => setTitle(event.target.value)} disabled={pending} /></label> : <>
          <div className="agent-setup-options">
            <section className="stack"><h3 className="form-section-title">职能角色</h3>
              <label className="field"><span className="sr-only">选择职能角色</span><select className="select" value={roleID} disabled={pending} onChange={event => selectRole(event.target.value)}>{!roleID && <option value="">当前自定义角色</option>}<optgroup label="常用角色">{BUILTIN_ROLES.map(role => <option key={role.id} value={role.id}>{role.name}</option>)}</optgroup>{!!personalRoles.length && <optgroup label="我的角色">{personalRoles.map(role => <option key={role.id} value={role.id}>{role.name}</option>)}</optgroup>}</select></label>
              <p className="hint agent-role-summary">{instructions || '通用协作，不添加额外的角色说明。'}</p>
              <details className="agent-optional"><summary>调整角色说明</summary><div className="stack">
                <label className="field"><span className="label">角色名称</span><input className="input" value={roleName} maxLength={40} disabled={pending} onChange={event => setRoleName(event.target.value)} /></label>
                <label className="field"><span className="label">工作说明</span><textarea className="textarea" rows={4} maxLength={5000} value={instructions} disabled={pending} onChange={event => setInstructions(event.target.value)} placeholder="告诉 Agent 怎样帮助你；通用角色可以留空。" /></label>
                <p className="hint">角色只提供工作说明，不改变框架、模型或访问权限。</p>
                <div className="row"><button className="btn btn-sm" type="button" disabled={pending || !roleName.trim()} onClick={() => void saveRole()}>{roleID.startsWith('personal-') ? '更新个人预设' : '保存为个人预设'}</button>{presetNotice && <span className="hint" role="status">{presetNotice}</span>}</div>
              </div></details>
              <details className="agent-optional"><summary>{mode === 'create' ? '项目、名称与子目录（选填）' : '项目归属'}</summary><div className="stack">
                <label className="field"><span className="label">归属项目（可稍后整理）</span><select className="select" value={projectID} disabled={pending} onChange={event => setProjectID(event.target.value)}><option value="">不指定项目</option>{projectID && !ownProjects.some(project => project.id === projectID) && <option value={projectID}>当前关联项目</option>}{ownProjects.map(project => <option key={project.id} value={project.id}>{text(project, 'name')}</option>)}</select></label>
                {projects.hasNextPage && <button type="button" className="btn btn-ghost btn-sm" disabled={projects.isFetchingNextPage} onClick={() => void projects.fetchNextPage()}>加载更多项目</button>}
                {mode === 'create' && <><label className="field"><span className="label">会话名称（选填）</span><input className="input" maxLength={120} value={title} disabled={pending} onChange={event => setTitle(event.target.value)} placeholder="留空时取任务第一行" /></label>
                  <label className="field"><span className="label">创建子目录（选填）</span><input className="input" maxLength={60} value={directoryName} disabled={pending} onChange={event => { setDirectoryName(event.target.value); setWorkspace(undefined); }} placeholder="在接下来选择的目录中创建" /></label>
                </>}
              </div></details>
            </section>
            <section className="stack"><div className="row"><h3 className="form-section-title">{framework.name} 设置</h3>{connected && <button className="btn btn-ghost btn-sm" type="button" disabled={pending || !capability && !capabilityError} onClick={() => setCapabilityRefresh(value => value + 1)}><RefreshCw className="i" />重新读取配置</button>}</div>
              {!capability && connected && !capabilityError && <p className="hint" role="status">正在读取此工作区的配置…</p>}
              <ErrorNotice error={capabilityError} />
              {capability && <>
                <div className="agent-model-options">
                  {capability.canSelectModel && <div className="stack"><label className="field"><span className="label">模型</span><select aria-label="模型" className="select" value={customModel ? customModelValue : model} disabled={pending} onChange={event => { const custom = event.target.value === customModelValue; setManualModel(custom); setModel(custom ? '' : event.target.value); setEffort(''); }}><option value="">继承本机配置{capability.model?.value ? ` · ${capability.model.value}` : ''}</option>{capability.models.map(item => <option key={item.id} value={item.id}>{item.name}</option>)}<option value={customModelValue}>手动输入模型 ID…</option></select></label>
                    {customModel && <label className="field"><span className="label">模型 ID</span><input className="input" aria-label="模型 ID" aria-describedby="agent-model-id-help" value={model} maxLength={200} disabled={pending} autoCapitalize="none" autoCorrect="off" spellCheck={false} onChange={event => { setManualModel(true); setModel(event.target.value); setEffort(''); }} placeholder="填写本机 CLI 接受的模型 ID" /><span id="agent-model-id-help" className="hint">用于自定义模型或代理服务；是否可用由 CLI 在发送时确认。</span></label>}
                  </div>}
                  {capability.canSelectEffort && <label className="field"><span className="label">推理强度</span><select aria-label="推理强度" className="select" value={effort} disabled={pending || !availableEfforts.length} onChange={event => setEffort(event.target.value)}><option value="">继承本机配置{capability.effort?.value ? ` · ${effortLabel(capability.effort.value)}` : ''}</option>{effort && !availableEfforts.includes(effort) && <option value={effort} disabled>{effort}（请重新选择）</option>}{availableEfforts.map(value => <option key={value} value={value}>{effortLabel(value)}</option>)}</select>{!availableEfforts.length && <span className="hint">尚未取得此模型的可选强度，发送时沿用 CLI 配置。</span>}{invalidEffort && <span className="hint" role="alert">此模型未列出 {effort}，请重新选择强度。</span>}</label>}
                </div>
                <p className="hint">本机模型：{capability.model?.value || '由 CLI 决定'}{capability.model?.value && `（${configurationSource(capability.model.source)}）`}<br />本机强度：{capability.effort?.value ? effortLabel(capability.effort.value) : '由 CLI 决定'}{capability.effort?.value && `（${configurationSource(capability.effort.source)}）`}</p>
                {(capability.canSelectModel || capability.canSelectEffort) && <p className="hint">这里的选择只应用于当前会话，不改写 CLI 的配置文件。</p>}
                {capability.permissions && <label className="row"><input type="checkbox" checked={fullAccess} disabled={pending} onChange={event => setFullAccess(event.target.checked)} /><span>完全访问此本机会话</span></label>}
                {capability.notice && <p className={capability.canRun === false ? 'alert alert-warn' : 'hint'}>{capability.notice}</p>}
                {!capability.installed && <p className="alert alert-warn">尚未找到 {framework.name}。安装并完成工具登录后，重新打开设置。</p>}
              </>}
              <p className="hint">{framework.hint}</p>
              {mode === 'create' && <><button className="btn" type="button" disabled={pending} onClick={() => void act(async () => { const version = configurationVersion.current; const value = await native<{ token: string; path: string }>('chooseWorkspace', { directoryName }); if (mounted.current && version === configurationVersion.current) setWorkspace(value); })}><Folder className="i" />{workspace ? '重新选择工作区' : connected ? '选择工作区' : '在 Mac 选择工作区'}</button>{workspace && <p className="agent-workspace-path mono">{workspace.path}</p>}</>}
            </section>
          </div>
        </>}
        <ErrorNotice error={error} />
        {!connected && <p className="hint">当前可预先配置任务；执行需要 Mac 工作台中已安装、已登录的对应 CLI。</p>}
        <div className="agent-setup-footer"><span className="hint">{mode === 'create' ? '创建只保留会话，不会立即执行任务。' : '修改仅应用于这个会话。'}</span><button className="btn btn-primary" type="submit" disabled={pending || (connected && mode !== 'rename' && (!capability || !capability.installed || capability.canRun === false)) || (connected && mode === 'create' && !workspace)}>{pending ? '正在处理…' : mode === 'create' ? '创建会话，继续编辑' : '保存设置'}</button></div>
      </form>
    </Dialog>}
    {files && <Dialog title="工作区预览" onClose={() => { fileRequest.current++; readRequest.current++; setFiles(undefined); setPreview(undefined); }}>
      <div className="stack"><p className="mono">{filePath || '/'}</p><button className="btn" disabled={pending || !filePath} onClick={() => void act(() => listFiles(filePath.split('/').slice(0, -1).join('/')))}>上一级</button>
        <div className="agent-file-list">{files.map(file => <button className="btn btn-ghost" disabled={pending} key={file.path} onClick={() => void act(() => file.directory ? listFiles(file.path) : readFile(file.path))}>{file.directory && <Folder className="i" />}{file.name}</button>)}</div>
        {preview && <><h3>{preview.path}</h3><pre className="agent-file-preview">{preview.text}</pre></>}
        <ErrorNotice error={error} /><label className="field"><span className="label">网页或本地开发地址</span><input className="input" value={browserURL} onChange={event => setBrowserURL(event.target.value)} /></label><button className="btn" disabled={pending} onClick={() => void act(async () => { await native('openBrowser', { text: browserURL }); })}><Globe className="i" />在内置浏览器打开</button>
      </div>
    </Dialog>}
  </>;
}

function DictationButton({ target, disabled, onText, onError }: { target: string; disabled?: boolean; onText: (text: string) => void; onError: (error: unknown) => void }) {
  const [listening, setListening] = useState(false);
  const active = useRef<SpeechRecognitionHandle | undefined>(undefined);
  const Constructor = speechRecognition();
  useEffect(() => {
    setListening(false);
    if (disabled && active.current) { const previous = active.current; active.current = undefined; previous.abort(); setListening(false); }
    return () => { const previous = active.current; active.current = undefined; previous?.abort(); };
  }, [target, disabled]);
  if (!Constructor) return null;
  function toggle() {
    if (active.current) { active.current.stop(); return; }
    const recognition = new Constructor!(); active.current = recognition;
    recognition.lang = 'zh-CN'; recognition.continuous = false; recognition.interimResults = false;
    recognition.onresult = event => {
      if (active.current !== recognition) return;
      let words = '';
      for (let index = event.resultIndex; index < event.results.length; index++) if (event.results[index].isFinal) words += event.results[index][0].transcript;
      if (words.trim()) onText(words.trim());
    };
    recognition.onerror = event => {
      if (active.current !== recognition || event.error === 'aborted') return;
      onError(new Error(event.error === 'not-allowed' ? '听写未获得麦克风权限，请允许后再试。' : event.error === 'no-speech' ? '没有识别到语音，可以再次点击听写。' : '听写暂时不可用，请直接输入文字。'));
    };
    recognition.onend = () => { if (active.current === recognition) { active.current = undefined; setListening(false); } };
    try { recognition.start(); setListening(true); } catch (error) { active.current = undefined; setListening(false); onError(error); }
  }
  return <button type="button" className="btn btn-ghost btn-sm" aria-pressed={listening} disabled={disabled} onClick={toggle}><Mic className="i" />{listening ? '结束听写' : '语音听写'}{listening && <span className="sr-only">内容进入草稿，不会自动发送</span>}</button>;
}

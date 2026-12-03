import {
  useCallback,
  useEffect,
  useMemo,
  useRef,
  useState,
  type ReactNode,
} from 'react';
import {
  Bell,
  BookmarkPlus,
  ChevronDown,
  ChevronRight,
  Compass,
  ExternalLink,
  FileCode2,
  FilePenLine,
  FileText,
  FileUp,
  FolderOpen,
  Globe,
  GripHorizontal,
  Headphones,
  Inbox,
  Menu,
  MessagesSquare,
  Mic,
  Monitor,
  Moon,
  PanelRightClose,
  PanelRightOpen,
  Pause,
  Pin,
  Play,
  Plus,
  Radio,
  Search,
  Settings,
  Shield,
  Sparkles,
  Square,
  Sun,
  Terminal,
  X,
} from 'lucide-react';
import { text, type Page, type Row } from '../../../../packages/workbench/src/api';
import { navigate, route, useRefresh, useResource, useRoute, useRuntime } from '../../../../packages/workbench/src/runtime';
import { Markdown } from '../../../../packages/workbench/src/ui';
import {
  applyDocumentTheme,
  FALLBACK_PERSONAS,
  StudioContext,
  type AgentHandoffDraft,
  type DrawerPayload,
  type DrawerTab,
  type ScratchpadDraft,
  type StudioToast,
} from './theme';

export type StudioCaptureBridge = {
  recording: boolean;
  paused: boolean;
  elapsed: number;
  mode?: 'audio' | 'screen';
  available?: boolean;
  onStartAudio: () => void;
  onStartScreen: () => void;
  onPauseToggle: () => void;
  onStop: () => void;
  onMark?: () => void;
  onImport: () => void;
  onDropFiles?: (files: File[]) => void;
};

export type StudioSidebarSession = {
  id: string;
  title: string;
  tool?: string;
  project_id?: string | null;
  state?: string;
  running?: boolean;
};

type StudioShellProps = {
  children: ReactNode;
  flushMain?: boolean;
  management?: boolean;
  cloudConnected?: boolean;
  pendingMaterials?: number;
  capture: StudioCaptureBridge;
  sessions?: StudioSidebarSession[];
  onSaveScratchpad?: (title: string, body: string, projectId?: string, existing?: { materialId?: string; revision?: number }) => Promise<void>;
  onOpenManagement?: () => void;
  onOpenNativeSettings?: () => void;
  onNativeLogin?: () => void;
  onOpenTerminal?: () => void;
  onOpenSync?: () => void;
  onOpenExternalUrl?: (url: string) => void;
  scratchpadRef?: React.MutableRefObject<((draft?: ScratchpadDraft) => void) | null>;
};

function fmtTime(ms: number) {
  const s = Math.max(0, Math.floor(ms / 1000));
  const m = Math.floor(s / 60);
  const rem = s % 60;
  return `${String(m).padStart(2, '0')}:${String(rem).padStart(2, '0')}`;
}

export function StudioShell({
  children,
  flushMain = false,
  management = false,
  cloudConnected = true,
  pendingMaterials = 0,
  capture,
  sessions = [],
  onSaveScratchpad,
  onOpenManagement,
  onOpenNativeSettings,
  onNativeLogin,
  onOpenTerminal,
  onOpenSync,
  onOpenExternalUrl,
  scratchpadRef,
}: StudioShellProps) {
  const { api, actor } = useRuntime();
  const refresh = useRefresh();
  const url = useRoute();
  const [theme, setTheme] = useState<'light' | 'dark'>(() => {
    const saved = document.documentElement.getAttribute('data-theme');
    return saved === 'dark' ? 'dark' : 'light';
  });
  const [sidebarOpen, setSidebarOpen] = useState(() => window.innerWidth > 960);
  const [drawerOpen, setDrawerOpen] = useState(false);
  const [drawerWidth, setDrawerWidth] = useState(440);
  const [drawer, setDrawer] = useState<DrawerPayload>({ tab: 'canvas' });
  const [scratchpadOpen, setScratchpadOpen] = useState(false);
  const [cmdkOpen, setCmdkOpen] = useState(false);
  const [cmdkQuery, setCmdkQuery] = useState('');
  const [toasts, setToasts] = useState<StudioToast[]>([]);
  const [handoff, setHandoff] = useState<AgentHandoffDraft | null>(null);
  const [markerCount, setMarkerCount] = useState(0);

  // Minimal draggable floating scratchpad state (no title field, Enter=save, Cmd+Enter/Shift+Enter=newline)
  const [padBody, setPadBody] = useState('');
  const [padProject, setPadProject] = useState('');
  const [padProjectOpen, setPadProjectOpen] = useState(false);
  const [padMaterialId, setPadMaterialId] = useState<string | undefined>();
  const [padRevision, setPadRevision] = useState<number | undefined>();
  const [padSaving, setPadSaving] = useState(false);
  const [padStatus, setPadStatus] = useState('');
  const [padPos, setPadPos] = useState<{ x: number; y: number } | null>(null);
  const padInputRef = useRef<HTMLTextAreaElement | null>(null);

  // Topbar global file drop zone state
  const [topbarDropActive, setTopbarDropActive] = useState(false);
  const dropDepthRef = useRef(0);

  // Collapsible sidebar sections ("能折叠就不要展开")
  const [sessionsExpanded, setSessionsExpanded] = useState(true);
  const [projectsExpanded, setProjectsExpanded] = useState(false);

  const openScratchpadWith = useCallback((draft: ScratchpadDraft) => {
    const merged = draft.title && draft.body && !draft.body.startsWith(draft.title)
      ? `${draft.title}\n${draft.body}`
      : draft.body || draft.title || '';
    setPadBody(merged);
    setPadProject(draft.projectId || '');
    setPadMaterialId(draft.materialId);
    setPadRevision(draft.revision);
    setPadStatus('');
    setScratchpadOpen(true);
    window.setTimeout(() => padInputRef.current?.focus(), 40);
  }, []);

  useEffect(() => {
    if (!scratchpadRef) return;
    scratchpadRef.current = (draft?: ScratchpadDraft) => {
      if (draft) {
        openScratchpadWith(draft);
      } else {
        setPadMaterialId(undefined);
        setPadRevision(undefined);
        setScratchpadOpen(true);
        window.setTimeout(() => padInputRef.current?.focus(), 40);
      }
    };
    return () => {
      scratchpadRef.current = null;
    };
  }, [scratchpadRef, openScratchpadWith]);

  const openExternalUrl = useCallback(
    (targetUrl: string) => {
      const cleaned = targetUrl.trim();
      if (!cleaned) return;
      if (onOpenExternalUrl) {
        onOpenExternalUrl(cleaned);
      } else {
        window.open(cleaned, '_blank', 'noopener,noreferrer');
      }
    },
    [onOpenExternalUrl],
  );

  // Drawer reader controls
  const [readerMode, setReaderMode] = useState<'article' | 'bilingual'>('article');
  const [assistBusy, setAssistBusy] = useState(false);
  const [previewInput, setPreviewInput] = useState('http://localhost:5173');
  const audioRef = useRef<HTMLAudioElement | null>(null);

  const projectsQuery = useResource<Page<Row>>(cloudConnected ? api.path('/projects') : undefined);
  const cloudSessionsQuery = useResource<Page<Row>>(
    cloudConnected && sessions.length === 0 ? api.path('/agent-sessions?limit=15') : undefined,
  );
  const radarCountQuery = useResource<Page<Row>>(
    cloudConnected && !management ? api.path('/radar/entries?unread_only=true&limit=20') : undefined,
  );

  const projects = projectsQuery.data?.items ?? [];
  const mergedSessions: StudioSidebarSession[] = useMemo(() => {
    if (sessions.length > 0) return sessions;
    return (cloudSessionsQuery.data?.items ?? []).map((item) => ({
      id: item.id,
      title: text(item, 'title') || '未命名会话',
      tool: text(item, 'agent') || undefined,
      project_id: typeof item.project_id === 'string' ? item.project_id : null,
      state: text(item, 'state') || 'stopped',
    }));
  }, [sessions, cloudSessionsQuery.data]);

  const toggleTheme = useCallback(() => {
    setTheme((prev) => {
      const next = prev === 'light' ? 'dark' : 'light';
      applyDocumentTheme(next);
      return next;
    });
  }, []);

  const notify = useCallback((toast: Omit<StudioToast, 'id'>) => {
    const id = `${Date.now()}-${Math.random().toString(36).slice(2, 7)}`;
    setToasts((prev) => [...prev.slice(-3), { ...toast, id }]);
    window.setTimeout(() => {
      setToasts((prev) => prev.filter((item) => item.id !== id));
    }, toast.actions?.length ? 9000 : 4500);
  }, []);

  const openDrawer = useCallback((payload: DrawerPayload) => {
    setDrawer(payload);
    setReaderMode(payload.bilingualMarkdown ? 'bilingual' : 'article');
    if (payload.previewUrl) setPreviewInput(payload.previewUrl);
    setDrawerOpen(true);
  }, []);

  const closeDrawer = useCallback(() => setDrawerOpen(false), []);

  const launchAgentWithHandoff = useCallback((draft: AgentHandoffDraft) => {
    setHandoff(draft);
    navigate('/agents');
  }, []);

  const clearHandoff = useCallback(() => setHandoff(null), []);

  // Global keyboard shortcuts:
  // Cmd+K (search), Cmd+\ (sidebar), Cmd+. (drawer),
  // Opt+Cmd+R (audio), Opt+Cmd+S (screen), Opt+Cmd+N (scratchpad)
  useEffect(() => {
    const onKeyDown = (event: KeyboardEvent) => {
      const mod = event.metaKey || event.ctrlKey;
      if (mod && event.altKey && event.code === 'KeyR' && !management) {
        event.preventDefault();
        if (capture.recording) capture.onStop();
        else capture.onStartAudio();
      } else if (mod && event.altKey && event.code === 'KeyS' && !management) {
        event.preventDefault();
        if (capture.recording) capture.onStop();
        else capture.onStartScreen();
      } else if (mod && event.altKey && event.code === 'KeyN' && !management) {
        event.preventDefault();
        setScratchpadOpen((open) => {
          const next = !open;
          if (next) window.setTimeout(() => padInputRef.current?.focus(), 40);
          return next;
        });
      } else if (mod && !event.altKey && event.key.toLowerCase() === 'k') {
        event.preventDefault();
        setCmdkOpen((open) => !open);
        setCmdkQuery('');
      } else if (mod && !event.altKey && event.key === '\\') {
        event.preventDefault();
        setSidebarOpen((open) => !open);
      } else if (mod && !event.altKey && event.key === '.') {
        event.preventDefault();
        setDrawerOpen((open) => !open);
      } else if (event.key === 'Escape' && cmdkOpen) {
        setCmdkOpen(false);
      }
    };
    window.addEventListener('keydown', onKeyDown);
    return () => window.removeEventListener('keydown', onKeyDown);
  }, [cmdkOpen, capture, management]);

  // Scratchpad pointer drag handler
  function startDragScratchpad(event: React.MouseEvent<HTMLDivElement>) {
    if ((event.target as HTMLElement).closest('button, select, input')) return;
    event.preventDefault();
    const card = event.currentTarget.closest('.floating-scratchpad') as HTMLElement | null;
    if (!card) return;
    const rect = card.getBoundingClientRect();
    const offsetX = event.clientX - rect.left;
    const offsetY = event.clientY - rect.top;
    const width = rect.width;
    const height = rect.height;
    const onMove = (moveEvent: MouseEvent) => {
      const x = Math.min(Math.max(8, moveEvent.clientX - offsetX), Math.max(8, window.innerWidth - width - 8));
      const y = Math.min(Math.max(54, moveEvent.clientY - offsetY), Math.max(54, window.innerHeight - height - 8));
      setPadPos({ x, y });
    };
    const onUp = () => {
      window.removeEventListener('mousemove', onMove);
      window.removeEventListener('mouseup', onUp);
    };
    window.addEventListener('mousemove', onMove);
    window.addEventListener('mouseup', onUp);
  }

  // Topbar drag-and-drop file handler (entire topbar = drop zone, no dedicated button needed!)
  function handleTopbarDragEnter(event: React.DragEvent) {
    if (!event.dataTransfer?.types?.includes('Files')) return;
    event.preventDefault();
    dropDepthRef.current += 1;
    setTopbarDropActive(true);
  }
  function handleTopbarDragOver(event: React.DragEvent) {
    if (!event.dataTransfer?.types?.includes('Files')) return;
    event.preventDefault();
    event.dataTransfer.dropEffect = 'copy';
  }
  function handleTopbarDragLeave(event: React.DragEvent) {
    if (!event.dataTransfer?.types?.includes('Files')) return;
    event.preventDefault();
    dropDepthRef.current = Math.max(0, dropDepthRef.current - 1);
    if (dropDepthRef.current === 0) setTopbarDropActive(false);
  }
  function handleTopbarDrop(event: React.DragEvent) {
    event.preventDefault();
    dropDepthRef.current = 0;
    setTopbarDropActive(false);
    const files = Array.from(event.dataTransfer?.files ?? []);
    if (files.length === 0) return;
    if (capture.onDropFiles) {
      capture.onDropFiles(files);
      notify({ title: `已投递 ${files.length} 个文件`, detail: files.map((f) => f.name).slice(0, 3).join('、'), tone: 'ok' });
    } else {
      capture.onImport();
    }
  }

  // Reset marker count when a recording stops
  useEffect(() => {
    if (!capture.recording) setMarkerCount(0);
  }, [capture.recording]);

  // Resizable drawer drag handler
  function startResize(event: React.MouseEvent) {
    event.preventDefault();
    const startX = event.clientX;
    const startW = drawerWidth;
    const onMove = (moveEvent: MouseEvent) => {
      const delta = startX - moveEvent.clientX;
      setDrawerWidth(Math.min(760, Math.max(320, startW + delta)));
    };
    const onUp = () => {
      window.removeEventListener('mousemove', onMove);
      window.removeEventListener('mouseup', onUp);
    };
    window.addEventListener('mousemove', onMove);
    window.addEventListener('mouseup', onUp);
  }

  async function saveScratchpad() {
    const body = padBody.trim();
    if (!body || padSaving) return;
    setPadSaving(true);
    setPadStatus('');
    const autoTitle = body.split('\n').find((line) => line.trim())?.trim().slice(0, 60) || '随手记';
    try {
      if (onSaveScratchpad) {
        await onSaveScratchpad(autoTitle, body, padProject || undefined, {
          materialId: padMaterialId,
          revision: padRevision,
        });
      } else {
        const created = await api.write<Row>('/v1/materials', {
          title: autoTitle,
          kind: 'note',
          text: body,
        });
        if (padProject && created.id) {
          await api.write(`/v1/materials/${created.id}/assign`, { project_id: padProject }, { revision: created.revision });
        }
        refresh();
      }
      setPadStatus('已保存');
      notify({
        title: `已记下「${autoTitle}」`,
        tone: 'ok',
      });
      setPadBody('');
      setPadMaterialId(undefined);
      setPadRevision(undefined);
      window.setTimeout(() => setPadStatus(''), 1200);
    } catch (error) {
      setPadStatus(error instanceof Error ? error.message : '保存失败');
    } finally {
      setPadSaving(false);
    }
  }

  async function runDrawerAssist(mode: 'summary' | 'bilingual') {
    if (!drawer.entryId || assistBusy) return;
    setAssistBusy(true);
    try {
      const updated = await api.write<Row>(`/v1/radar/entries/${drawer.entryId}/assist`, { mode });
      setDrawer((prev) => ({
        ...prev,
        aiSummary: typeof updated.ai_summary === 'string' ? updated.ai_summary : prev.aiSummary,
        bilingualMarkdown: typeof updated.bilingual_markdown === 'string' ? updated.bilingual_markdown : prev.bilingualMarkdown,
      }));
      if (mode === 'bilingual') setReaderMode('bilingual');
    } catch (error) {
      notify({ title: 'AI 提炼暂不可用', detail: error instanceof Error ? error.message : '请稍后重试', tone: 'warn' });
    } finally {
      setAssistBusy(false);
    }
  }

  const contextValue = useMemo(
    () => ({
      theme,
      toggleTheme,
      drawerOpen,
      drawer,
      openDrawer,
      closeDrawer,
      scratchpadOpen,
      setScratchpadOpen,
      openScratchpadWith,
      openExternalUrl,
      openCmdK: () => {
        setCmdkQuery('');
        setCmdkOpen(true);
      },
      notify,
      handoff,
      launchAgentWithHandoff,
      clearHandoff,
    }),
    [theme, toggleTheme, drawerOpen, drawer, openDrawer, closeDrawer, scratchpadOpen, openScratchpadWith, openExternalUrl, notify, handoff, launchAgentWithHandoff, clearHandoff],
  );

  const path = url.pathname;
  const unreadRadar = radarCountQuery.data?.items.length ?? 0;

  const cmdkItems = useMemo(() => {
    const base = [
      { id: 'new-agent', label: '新建 Agent 角色窗口', hint: '零弹窗直达', action: () => navigate('/agents') },
      { id: 'focus', label: '今日焦点首页', hint: '待办与情报脉冲', action: () => navigate('/') },
      { id: 'radar', label: '情报雷达 (tidings-rss)', hint: '行业脉冲与精选源', action: () => navigate('/radar') },
      { id: 'materials', label: '统一资料库', hint: '录音/文档/剪藏', action: () => navigate('/inbox') },
      { id: 'projects', label: '项目工作台', hint: '一页纸概览与交付', action: () => navigate('/projects') },
      { id: 'record-audio', label: '立即开始录音', hint: '顶部声波岛', action: () => capture.onStartAudio() },
      { id: 'scratchpad', label: '打开悬浮随手记', hint: '右下角便签', action: () => setScratchpadOpen(true) },
      ...(onOpenTerminal ? [{ id: 'native-terminal', label: '打开本机终端 (Shell)', hint: 'Mac 原生', action: onOpenTerminal }] : []),
      ...(!cloudConnected && onNativeLogin ? [{ id: 'native-login', label: '连接云端账号（系统登录）', hint: '解锁项目与情报雷达', action: onNativeLogin }] : []),
      ...(onOpenSync ? [{ id: 'native-sync', label: '本地文件夹双向同步', hint: 'Mac 原生', action: onOpenSync }] : []),
      ...(onOpenNativeSettings ? [{ id: 'native-settings', label: 'Mac 设备与连接设置', hint: '钥匙串 / 权限', action: onOpenNativeSettings }] : []),
      { id: 'theme', label: theme === 'light' ? '切换深空靛蓝主题' : '切换暖云白浅色主题', hint: '外观', action: toggleTheme },
      ...FALLBACK_PERSONAS.map((persona) => ({
        id: `persona-${persona.id}`,
        label: `唤起 ${persona.badge} ${persona.name}`,
        hint: persona.description,
        action: () => launchAgentWithHandoff({ personaId: persona.id, prompt: '', title: persona.name }),
      })),
      ...projects.slice(0, 8).map((proj) => ({
        id: `proj-${proj.id}`,
        label: `进入项目：${text(proj, 'name')}`,
        hint: '项目一页纸',
        action: () => navigate(`/projects/${proj.id}`),
      })),
    ];
    const q = cmdkQuery.trim().toLowerCase();
    return q ? base.filter((item) => (item.label + ' ' + item.hint).toLowerCase().includes(q)) : base;
  }, [cmdkQuery, projects, theme, toggleTheme, capture, launchAgentWithHandoff, cloudConnected, onNativeLogin, onOpenTerminal, onOpenSync, onOpenNativeSettings]);

  return (
    <StudioContext.Provider value={contextValue}>
      <div className="studio-root">
        {/* Top Single-Layer Borderless Bar = Global File Drop Target + Capture Island */}
        <header
          className={`studio-topbar${topbarDropActive ? ' is-drop-active' : ''}`}
          onDragEnter={handleTopbarDragEnter}
          onDragOver={handleTopbarDragOver}
          onDragLeave={handleTopbarDragLeave}
          onDrop={handleTopbarDrop}
          title="拖入任意文件到顶部栏即可直接投递到资料库"
        >
          {topbarDropActive && (
            <div className="studio-topbar-drop-banner">
              <FileUp size={15} /> 松手即可投递到资料库
            </div>
          )}

          <div className="studio-topbar-left">
            <button
              type="button"
              className="studio-pill"
              onClick={() => setSidebarOpen((open) => !open)}
              title="侧栏 (⌘\)"
              aria-label="切换侧栏"
            >
              <Menu size={16} />
            </button>
            <a className="studio-brand" href={route('/')}>
              <span className="studio-brand-dot" aria-hidden="true" />
              <span>{management ? '管理中心' : 'FDE Studio'}</span>
            </a>
          </div>

          {/* Center: 3-Action Capture Island (Audio / Screen / Scratchpad) + Shortcuts */}
          {!management ? (
            <div className={`capture-island${capture.recording ? ' is-recording' : ''}`} role="region" aria-label="快捷采集岛">
              {capture.recording ? (
                <>
                  <span className={`wave-bars${capture.paused ? ' is-paused' : ''}`} aria-hidden="true">
                    <span className="wave-bar" />
                    <span className="wave-bar" />
                    <span className="wave-bar" />
                    <span className="wave-bar" />
                    <span className="wave-bar" />
                  </span>
                  <span style={{ fontSize: 12, fontWeight: 600, fontVariantNumeric: 'tabular-nums', padding: '0 4px' }}>
                    {capture.mode === 'screen' ? '录屏' : '录音'} {fmtTime(capture.elapsed)}
                  </span>
                  <button
                    type="button"
                    className="studio-pill"
                    onClick={() => {
                      setMarkerCount((n) => n + 1);
                      capture.onMark?.();
                      notify({ title: `重点标记 #${markerCount + 1}`, detail: fmtTime(capture.elapsed), tone: 'ok' });
                    }}
                    title="打重点标记"
                  >
                    <Pin size={14} /> 重点{markerCount > 0 ? ` (${markerCount})` : ''}
                  </button>
                  <button type="button" className="studio-pill" onClick={capture.onPauseToggle}>
                    {capture.paused ? <><Play size={14} /> 继续</> : <><Pause size={14} /> 暂停</>}
                  </button>
                  <button type="button" className="studio-pill is-danger" onClick={capture.onStop}>
                    <Square size={13} /> 停止
                  </button>
                </>
              ) : (
                <>
                  <button type="button" className="studio-pill" onClick={capture.onStartAudio} title="一键录音 (⌥⌘R)">
                    <Mic size={14} /> 录音 <span className="kbd-hint">⌥⌘R</span>
                  </button>
                  <button type="button" className="studio-pill" onClick={capture.onStartScreen} title="一键录屏 (⌥⌘S)">
                    <Monitor size={14} /> 录屏 <span className="kbd-hint">⌥⌘S</span>
                  </button>
                  <button
                    type="button"
                    className={`studio-pill${scratchpadOpen ? ' is-active' : ''}`}
                    onClick={() => {
                      setScratchpadOpen((open) => {
                        const next = !open;
                        if (next) window.setTimeout(() => padInputRef.current?.focus(), 40);
                        return next;
                      });
                    }}
                    title="随手记 (⌥⌘N)"
                  >
                    <FilePenLine size={14} /> 随手记 <span className="kbd-hint">⌥⌘N</span>
                  </button>
                </>
              )}
            </div>
          ) : (
            <div className="capture-island">
              <span className="studio-pill is-active"><Shield size={14} /> 管理员会话</span>
            </div>
          )}

          <div className="studio-topbar-right">
            <button
              type="button"
              className="studio-pill is-soft"
              onClick={() => {
                setCmdkQuery('');
                setCmdkOpen(true);
              }}
              title="命令与搜索 (⌘K)"
            >
              <Search size={14} />
              <span className="kbd-hint">⌘K</span>
            </button>
            {onOpenTerminal && (
              <button
                type="button"
                className="studio-pill"
                onClick={onOpenTerminal}
                title="本地终端 (⌘T)"
                aria-label="打开本地终端"
              >
                <Terminal size={15} />
              </button>
            )}
            <button
              type="button"
              className="studio-pill"
              onClick={toggleTheme}
              title={theme === 'light' ? '深色主题' : '暖浅色主题'}
              aria-label="切换主题"
            >
              {theme === 'light' ? <Moon size={15} /> : <Sun size={15} />}
            </button>
            <button
              type="button"
              className={`studio-pill${drawerOpen ? ' is-active' : ''}`}
              onClick={() => setDrawerOpen((open) => !open)}
              title="右侧抽屉 (⌘.)"
              aria-label="切换右侧抽屉"
            >
              {drawerOpen ? <PanelRightClose size={15} /> : <PanelRightOpen size={15} />}
            </button>
          </div>
        </header>

        {/* Main 3-Pane Adaptive Body */}
        <div className="studio-body">
          {/* Left Collapsible Navigation & Unified Agent Tree */}
          <aside className={`studio-sidebar${sidebarOpen ? '' : ' is-collapsed'}`} aria-label="主导航">
            {!management && (
              <button
                type="button"
                className="studio-pill is-solid"
                style={{ width: '100%', height: 36, borderRadius: 12 }}
                onClick={() => {
                  clearHandoff();
                  navigate('/agents');
                }}
              >
                <Plus size={15} /> 新建角色窗口
              </button>
            )}

            <nav style={{ display: 'flex', flexDirection: 'column', gap: 3 }}>
              <a className={`studio-nav-item${path === '/' ? ' is-active' : ''}`} href={route('/')}>
                <Sparkles size={15} />
                <span>{management ? '管理总览' : '今日焦点'}</span>
              </a>
              {!management && (
                <a className={`studio-nav-item${path.startsWith('/radar') ? ' is-active' : ''}`} href={route('/radar')}>
                  <Radio size={15} />
                  <span>情报雷达</span>
                  {unreadRadar > 0 && (
                    <span
                      style={{
                        marginLeft: 'auto',
                        fontSize: 11,
                        padding: '1px 7px',
                        borderRadius: 999,
                        background: 'var(--studio-accent-soft)',
                        color: 'var(--studio-accent)',
                        fontWeight: 600,
                      }}
                    >
                      {unreadRadar >= 20 ? '20+' : unreadRadar}
                    </span>
                  )}
                </a>
              )}
              <a className={`studio-nav-item${path.startsWith('/inbox') || path.startsWith('/materials') ? ' is-active' : ''}`} href={route('/inbox')}>
                <Inbox size={15} />
                <span>资料库</span>
                {pendingMaterials > 0 && (
                  <span style={{ marginLeft: 'auto', fontSize: 11, color: 'var(--studio-text-3)' }}>
                    {pendingMaterials} 待同步
                  </span>
                )}
              </a>
              <a className={`studio-nav-item${path.startsWith('/projects') ? ' is-active' : ''}`} href={route('/projects')}>
                <FolderOpen size={15} />
                <span>项目</span>
                {projects.length > 0 && (
                  <span style={{ marginLeft: 'auto', fontSize: 11, color: 'var(--studio-text-3)' }}>
                    {projects.length}
                  </span>
                )}
              </a>
              <a className={`studio-nav-item${path.startsWith('/agents') ? ' is-active' : ''}`} href={route('/agents')}>
                <MessagesSquare size={15} />
                <span>{management ? 'Agent 历史' : 'Agent 窗口'}</span>
              </a>
            </nav>

            {/* Collapsible Sessions & Projects Tree */}
            {!management && (
              <>
                <button
                  type="button"
                  className="studio-section-label"
                  style={{ background: 'none', border: 'none', width: '100%', cursor: 'pointer', textAlign: 'left' }}
                  onClick={() => setSessionsExpanded((v) => !v)}
                >
                  <span style={{ display: 'inline-flex', alignItems: 'center', gap: 4 }}>
                    {sessionsExpanded ? <ChevronDown size={12} /> : <ChevronRight size={12} />}
                    近期对话{mergedSessions.length > 0 ? ` (${mergedSessions.length})` : ''}
                  </span>
                </button>
                {sessionsExpanded && (
                  <div style={{ display: 'flex', flexDirection: 'column', gap: 2 }}>
                    {mergedSessions.slice(0, 7).map((session) => (
                      <a
                        key={session.id}
                        className={`studio-nav-item${url.searchParams.get('conversation') === session.id ? ' is-active' : ''}`}
                        href={route(`/agents?conversation=${session.id}`)}
                        style={{ padding: '6px 10px', fontSize: 12.5 }}
                      >
                        <span
                          style={{
                            width: 7,
                            height: 7,
                            borderRadius: 999,
                            flexShrink: 0,
                            background: session.running || session.state === 'running' ? '#10b981' : 'var(--studio-border-strong)',
                          }}
                        />
                        <span style={{ overflow: 'hidden', textOverflow: 'ellipsis', whiteSpace: 'nowrap', flex: 1 }}>
                          {session.title}
                        </span>
                        {session.tool && (
                          <span style={{ fontSize: 10.5, color: 'var(--studio-text-3)', textTransform: 'uppercase' }}>
                            {session.tool.slice(0, 5)}
                          </span>
                        )}
                      </a>
                    ))}
                  </div>
                )}

                {projects.length > 0 && (
                  <>
                    <button
                      type="button"
                      className="studio-section-label"
                      style={{ background: 'none', border: 'none', width: '100%', cursor: 'pointer', textAlign: 'left' }}
                      onClick={() => setProjectsExpanded((v) => !v)}
                    >
                      <span style={{ display: 'inline-flex', alignItems: 'center', gap: 4 }}>
                        {projectsExpanded ? <ChevronDown size={12} /> : <ChevronRight size={12} />}
                        活跃项目 ({projects.length})
                      </span>
                    </button>
                    {projectsExpanded && (
                      <div style={{ display: 'flex', flexDirection: 'column', gap: 2 }}>
                        {projects.slice(0, 6).map((proj) => (
                          <a
                            key={proj.id}
                            className={`studio-nav-item${path.startsWith(`/projects/${proj.id}`) ? ' is-active' : ''}`}
                            href={route(`/projects/${proj.id}`)}
                            style={{ padding: '6px 10px', fontSize: 12.5 }}
                          >
                            <Compass size={13} style={{ flexShrink: 0, opacity: 0.7 }} />
                            <span style={{ overflow: 'hidden', textOverflow: 'ellipsis', whiteSpace: 'nowrap' }}>
                              {text(proj, 'name')}
                            </span>
                          </a>
                        ))}
                      </div>
                    )}
                  </>
                )}
              </>
            )}

            {/* Compact Account, Sync & Settings Footer */}
            <div
              style={{
                marginTop: 'auto',
                paddingTop: 10,
                borderTop: '1px solid var(--studio-border)',
                display: 'flex',
                flexDirection: 'column',
                gap: 4,
              }}
            >
              <div style={{ display: 'flex', alignItems: 'center', gap: 6, padding: '4px 8px', fontSize: 12 }}>
                <span
                  style={{
                    width: 8,
                    height: 8,
                    borderRadius: 999,
                    background: cloudConnected ? '#10b981' : '#f59e0b',
                  }}
                />
                <span style={{ fontWeight: 600, flex: 1, overflow: 'hidden', textOverflow: 'ellipsis', whiteSpace: 'nowrap' }}>
                  {actor.display_name || '本机工作区'}
                </span>
                {!cloudConnected && onNativeLogin ? (
                  <button
                    type="button"
                    className="studio-pill is-solid"
                    style={{ height: 22, padding: '0 8px', fontSize: 11 }}
                    onClick={onNativeLogin}
                  >
                    连接云端
                  </button>
                ) : (
                  <span style={{ fontSize: 11, color: 'var(--studio-text-3)' }}>
                    {cloudConnected ? '云端在线' : '本机离线'}
                  </span>
                )}
              </div>
              <div style={{ display: 'flex', alignItems: 'center', gap: 4, flexWrap: 'wrap', padding: '0 4px' }}>
                <a className="studio-pill" style={{ height: 26, padding: '0 8px', fontSize: 11.5 }} href={route('/notifications')}>
                  <Bell size={12} /> 通知
                </a>
                {onOpenNativeSettings ? (
                  <button type="button" className="studio-pill" style={{ height: 26, padding: '0 8px', fontSize: 11.5 }} onClick={onOpenNativeSettings}>
                    <Settings size={12} /> 设置
                  </button>
                ) : (
                  <a className="studio-pill" style={{ height: 26, padding: '0 8px', fontSize: 11.5 }} href={route('/settings')}>
                    <Settings size={12} /> 设置
                  </a>
                )}
                {(actor.is_admin || onOpenManagement) && !management && (
                  onOpenManagement ? (
                    <button type="button" className="studio-pill" style={{ height: 26, padding: '0 8px', fontSize: 11.5 }} onClick={onOpenManagement}>
                      <Shield size={12} /> 管理
                    </button>
                  ) : (
                    <a className="studio-pill" style={{ height: 26, padding: '0 8px', fontSize: 11.5 }} href={route('/management')}>
                      <Shield size={12} /> 管理
                    </a>
                  )
                )}
              </div>
            </div>
          </aside>

          {/* Fluid Main Stage */}
          <main className={`studio-main${flushMain ? ' is-flush' : ''}`}>{children}</main>

          {/* Resizable Retractable 4-in-1 Right Drawer */}
          {drawerOpen && (
            <>
              <div className="studio-drawer-resizer" onMouseDown={startResize} title="拖拽调整宽度" />
              <aside className="studio-drawer" style={{ width: drawerWidth }} aria-label="右侧百变抽屉">
                <div className="studio-drawer-head">
                  <div style={{ display: 'flex', alignItems: 'center', gap: 4, flexWrap: 'wrap' }}>
                    {(
                      [
                        ['canvas', '产物/精读', FileText],
                        ['files', '文件/Diff', FileCode2],
                        ['browser', '实时预览', Globe],
                        ['audio', '波形回放', Headphones],
                      ] as const
                    ).map(([tabKey, label, Icon]) => (
                      <button
                        key={tabKey}
                        type="button"
                        className={`studio-pill${drawer.tab === tabKey ? ' is-active' : ''}`}
                        style={{ height: 28, padding: '0 9px', fontSize: 12 }}
                        onClick={() => setDrawer((prev) => ({ ...prev, tab: tabKey as DrawerTab }))}
                      >
                        <Icon size={13} /> {label}
                      </button>
                    ))}
                  </div>
                  <button type="button" className="studio-pill" style={{ width: 28, padding: 0 }} onClick={closeDrawer} aria-label="收起抽屉">
                    <X size={15} />
                  </button>
                </div>

                <div className="studio-drawer-body">
                  {drawer.tab === 'canvas' && (
                    <>
                      {drawer.title ? (
                        <>
                          <div>
                            <h3 style={{ margin: 0, fontSize: 16, lineHeight: 1.4 }}>{drawer.title}</h3>
                            {drawer.subtitle && (
                              <p style={{ margin: '4px 0 0', fontSize: 12, color: 'var(--studio-text-3)' }}>{drawer.subtitle}</p>
                            )}
                          </div>
                          <div style={{ display: 'flex', flexWrap: 'wrap', gap: 6 }}>
                            {drawer.entryId && (
                              <>
                                <button
                                  type="button"
                                  className="studio-pill is-soft"
                                  disabled={assistBusy}
                                  onClick={() => void runDrawerAssist('summary')}
                                >
                                  <Sparkles size={13} /> {assistBusy ? '提炼中…' : '3 句速读'}
                                </button>
                                <button
                                  type="button"
                                  className={`studio-pill${readerMode === 'bilingual' ? ' is-active' : ' is-soft'}`}
                                  disabled={assistBusy}
                                  onClick={() => {
                                    if (drawer.bilingualMarkdown) {
                                      setReaderMode((m) => (m === 'bilingual' ? 'article' : 'bilingual'));
                                    } else {
                                      void runDrawerAssist('bilingual');
                                    }
                                  }}
                                >
                                  🌐 双语对照
                                </button>
                              </>
                            )}
                            {drawer.sourceUrl && (
                              <button
                                type="button"
                                className="studio-pill is-soft"
                                onClick={() => openExternalUrl(drawer.sourceUrl!)}
                              >
                                <ExternalLink size={13} /> 原文链接
                              </button>
                            )}
                            {drawer.onAdoptProject && (
                              <button type="button" className="studio-pill is-solid" onClick={drawer.onAdoptProject}>
                                <BookmarkPlus size={13} /> 采入项目资料
                              </button>
                            )}
                          </div>

                          {drawer.aiSummary && (
                            <div className="lively-card tint-amber" style={{ padding: '12px 14px', fontSize: 13 }}>
                              <Markdown>{drawer.aiSummary}</Markdown>
                            </div>
                          )}

                          <div className="lively-card" style={{ padding: '14px 16px', fontSize: 13.5, lineHeight: 1.7 }}>
                            <Markdown>
                              {readerMode === 'bilingual' && drawer.bilingualMarkdown
                                ? drawer.bilingualMarkdown
                                : drawer.markdown || '暂无正文内容。'}
                            </Markdown>
                          </div>

                          {drawer.onHandoffAgent && (
                            <div className="lively-card tint-blue" style={{ padding: 12, display: 'flex', flexDirection: 'column', gap: 8 }}>
                              <span style={{ fontSize: 12, fontWeight: 600 }}>↗ 一键交给专家角色结合项目研判</span>
                              <div style={{ display: 'flex', flexWrap: 'wrap', gap: 6 }}>
                                {FALLBACK_PERSONAS.slice(0, 4).map((persona) => (
                                  <button
                                    key={persona.id}
                                    type="button"
                                    className="studio-pill is-soft"
                                    onClick={() => drawer.onHandoffAgent?.(persona.id)}
                                  >
                                    {persona.badge} {persona.shortName}
                                  </button>
                                ))}
                              </div>
                            </div>
                          )}
                        </>
                      ) : (
                        <div className="lively-card" style={{ textAlign: 'center', padding: 20, color: 'var(--studio-text-3)', fontSize: 12.5 }}>
                          点开文章、资料或 Agent 产物即可在此并排精读
                        </div>
                      )}
                    </>
                  )}

                  {drawer.tab === 'files' && (
                    <div style={{ display: 'flex', flexDirection: 'column', gap: 10 }}>
                      <div style={{ display: 'flex', alignItems: 'center', justifyContent: 'space-between', gap: 6 }}>
                        <div style={{ fontSize: 12.5, color: 'var(--studio-text-2)', overflow: 'hidden', textOverflow: 'ellipsis', whiteSpace: 'nowrap' }}>
                          {drawer.fileDir ? `目录：/${drawer.fileDir}` : '工作区文件与代码预览'}
                        </div>
                        {drawer.fileDir && drawer.onNavigateDir && (
                          <button
                            type="button"
                            className="studio-pill is-soft"
                            style={{ height: 24, fontSize: 11.5 }}
                            onClick={() => {
                              const parts = drawer.fileDir!.split('/').filter(Boolean);
                              parts.pop();
                              drawer.onNavigateDir?.(parts.join('/'));
                            }}
                          >
                            ↑ 上一级
                          </button>
                        )}
                      </div>
                      {drawer.activeFile && (
                        <div className="lively-card" style={{ padding: 12 }}>
                          <div style={{ display: 'flex', justifyContent: 'space-between', alignItems: 'center', marginBottom: 6 }}>
                            <code style={{ fontSize: 12, fontWeight: 600 }}>{drawer.activeFile.path}</code>
                            <button
                              type="button"
                              className="studio-pill"
                              style={{ height: 22, fontSize: 11 }}
                              onClick={() => setDrawer((prev) => ({ ...prev, activeFile: undefined }))}
                            >
                              返回列表
                            </button>
                          </div>
                          <pre style={{ margin: 0, fontSize: 11.5, lineHeight: 1.55, maxHeight: '55vh', overflow: 'auto', whiteSpace: 'pre-wrap' }}>
                            {drawer.activeFile.text}
                          </pre>
                        </div>
                      )}
                      {drawer.files && drawer.files.length > 0 ? (
                        <div style={{ display: 'flex', flexDirection: 'column', gap: 4 }}>
                          {drawer.files.map((file) => (
                            <button
                              key={file.path}
                              type="button"
                              className="studio-nav-item"
                              style={{ border: '1px solid var(--studio-border)', justifyContent: 'space-between', textAlign: 'left' }}
                              onClick={() => {
                                if (file.directory && drawer.onNavigateDir) {
                                  drawer.onNavigateDir(file.path);
                                } else if (!file.directory && drawer.onReadFile) {
                                  drawer.onReadFile(file.path);
                                }
                              }}
                            >
                              <span style={{ display: 'inline-flex', alignItems: 'center', gap: 6, overflow: 'hidden', textOverflow: 'ellipsis', whiteSpace: 'nowrap' }}>
                                {file.directory ? <FolderOpen size={13} /> : <FileCode2 size={13} />}
                                <span style={{ fontSize: 12.5 }}>{file.name || file.path}</span>
                              </span>
                              {file.status && <span style={{ fontSize: 11, color: 'var(--studio-accent)' }}>{file.status}</span>}
                            </button>
                          ))}
                        </div>
                      ) : !drawer.activeFile ? (
                        <div className="lively-card" style={{ fontSize: 12.5, color: 'var(--studio-text-3)', padding: 20, textAlign: 'center' }}>
                          在 Agent 窗口打开任意本机会话后，点击「工作区文件」即可直接浏览目录与预览源码。
                        </div>
                      ) : null}
                    </div>
                  )}

                  {drawer.tab === 'browser' && (
                    <div style={{ display: 'flex', flexDirection: 'column', gap: 10, height: '100%' }}>
                      <div style={{ display: 'flex', gap: 6 }}>
                        <input
                          className="input"
                          style={{ flex: 1, height: 32, borderRadius: 999, padding: '0 12px', fontSize: 12.5 }}
                          value={previewInput}
                          onChange={(e) => setPreviewInput(e.target.value)}
                          placeholder="输入本地或线上预览地址，如 http://localhost:5173"
                          onKeyDown={(e) => {
                            if (e.key === 'Enter') {
                              setDrawer((prev) => ({ ...prev, previewUrl: previewInput }));
                              openExternalUrl(previewInput);
                            }
                          }}
                        />
                        <button
                          type="button"
                          className="studio-pill is-solid"
                          onClick={() => {
                            setDrawer((prev) => ({ ...prev, previewUrl: previewInput }));
                            openExternalUrl(previewInput);
                          }}
                        >
                          <ExternalLink size={13} /> 打开预览
                        </button>
                      </div>
                      <div className="lively-card" style={{ padding: 16, fontSize: 12.5, color: 'var(--studio-text-2)', display: 'flex', flexDirection: 'column', gap: 10 }}>
                        <div>当前目标：<code>{drawer.previewUrl || previewInput}</code></div>
                        <div style={{ fontSize: 12, color: 'var(--studio-text-3)' }}>
                          在 Mac 客户端中会拉起独立安全的原生预览窗口，不污染工作区登录态。
                        </div>
                      </div>
                    </div>
                  )}

                  {drawer.tab === 'audio' && (
                    <div style={{ display: 'flex', flexDirection: 'column', gap: 12 }}>
                      <div className="lively-card tint-rose" style={{ padding: 16 }}>
                        <div style={{ fontWeight: 600, fontSize: 14, marginBottom: 8 }}>
                          🎧 {drawer.title || '音视频波形与打点回放'}
                        </div>
                        <div style={{ display: 'flex', alignItems: 'center', gap: 3, height: 42, marginBottom: 10 }}>
                          {Array.from({ length: 32 }, (_, idx) => (
                            <span
                              key={idx}
                              style={{
                                flex: 1,
                                height: `${24 + ((idx * 19) % 70)}%`,
                                borderRadius: 999,
                                background: idx % 5 === 0 ? 'var(--studio-accent)' : 'var(--studio-border-strong)',
                                opacity: 0.75,
                              }}
                            />
                          ))}
                        </div>
                        {drawer.audioUrl ? (
                          <audio ref={audioRef} controls src={drawer.audioUrl} style={{ width: '100%' }} />
                        ) : (
                          <p style={{ margin: 0, fontSize: 12.5, color: 'var(--studio-text-2)' }}>
                            录制完成或点开播客条目后，可在此直接拖动声波进度条回听，并一键跳转到「📌 重点标记」。
                          </p>
                        )}
                      </div>
                      {drawer.markers && drawer.markers.length > 0 && (
                        <div style={{ display: 'flex', flexDirection: 'column', gap: 6 }}>
                          <div style={{ fontSize: 12, fontWeight: 600, color: 'var(--studio-text-2)' }}>重点时间标记</div>
                          {drawer.markers.map((marker, idx) => (
                            <button
                              key={idx}
                              type="button"
                              className="studio-nav-item"
                              style={{ border: '1px solid var(--studio-border)' }}
                              onClick={() => {
                                if (audioRef.current) {
                                  audioRef.current.currentTime = marker.seconds;
                                  void audioRef.current.play();
                                }
                              }}
                            >
                              <Pin size={13} />
                              <span style={{ fontVariantNumeric: 'tabular-nums', fontWeight: 600 }}>
                                {fmtTime(marker.seconds * 1000)}
                              </span>
                              <span>{marker.label}</span>
                            </button>
                          ))}
                        </div>
                      )}
                    </div>
                  )}
                </div>
              </aside>
            </>
          )}
        </div>

        {/* Draggable Minimal Floating Scratchpad: No title, Enter=Save, Cmd+Enter/Shift+Enter=Newline */}
        {scratchpadOpen && (
          <section
            className="floating-scratchpad"
            aria-label="随手记"
            style={padPos ? { left: padPos.x, top: padPos.y } : { right: 18, bottom: 18 }}
          >
            <div className="scratchpad-drag-bar" onMouseDown={startDragScratchpad} title="按住拖动位置">
              <span style={{ fontSize: 12, fontWeight: 600, display: 'inline-flex', alignItems: 'center', gap: 5, color: 'var(--studio-text-2)' }}>
                <GripHorizontal size={13} /> 随手记
                {padStatus && <span style={{ color: '#059669', fontWeight: 500 }}>· {padStatus}</span>}
              </span>
              <div style={{ display: 'flex', alignItems: 'center', gap: 2 }}>
                {projects.length > 0 && (
                  <button
                    type="button"
                    className={`studio-pill${padProject ? ' is-active' : ''}`}
                    style={{ height: 22, padding: '0 6px', fontSize: 11 }}
                    onClick={() => setPadProjectOpen((v) => !v)}
                    title="可选：归入项目"
                  >
                    <FolderOpen size={11} />
                  </button>
                )}
                <button
                  type="button"
                  className="studio-pill"
                  style={{ width: 22, height: 22, padding: 0 }}
                  onClick={() => setScratchpadOpen(false)}
                  aria-label="收起随手记"
                >
                  <X size={13} />
                </button>
              </div>
            </div>

            {padProjectOpen && projects.length > 0 && (
              <div style={{ padding: '6px 10px 0' }}>
                <select
                  className="select"
                  style={{ width: '100%', height: 26, borderRadius: 8, fontSize: 11.5 }}
                  value={padProject}
                  onChange={(e) => {
                    setPadProject(e.target.value);
                    setPadProjectOpen(false);
                  }}
                  aria-label="归属项目"
                >
                  <option value="">暂存资料库</option>
                  {projects.map((p) => (
                    <option key={p.id} value={p.id}>
                      {text(p, 'name')}
                    </option>
                  ))}
                </select>
              </div>
            )}

            <textarea
              ref={padInputRef}
              className="scratchpad-textarea"
              autoFocus
              placeholder="输入内容…  Enter 保存 · ⌘↵ 换行"
              value={padBody}
              disabled={padSaving}
              onChange={(e) => setPadBody(e.target.value)}
              onKeyDown={(e) => {
                if (e.nativeEvent.isComposing) return;
                if (e.key === 'Enter' && (e.metaKey || e.ctrlKey)) {
                  e.preventDefault();
                  const el = e.currentTarget;
                  const start = el.selectionStart ?? padBody.length;
                  const end = el.selectionEnd ?? padBody.length;
                  const next = padBody.slice(0, start) + '\n' + padBody.slice(end);
                  setPadBody(next);
                  window.requestAnimationFrame(() => {
                    el.selectionStart = el.selectionEnd = start + 1;
                  });
                } else if (e.key === 'Enter' && !e.shiftKey) {
                  e.preventDefault();
                  void saveScratchpad();
                } else if (e.key === 'Escape') {
                  setScratchpadOpen(false);
                }
              }}
            />
          </section>
        )}

        {/* Non-blocking Toast Stack */}
        {toasts.length > 0 && (
          <div className="studio-toasts" role="status" aria-live="polite">
            {toasts.map((toast) => (
              <div key={toast.id} className="studio-toast">
                <div style={{ display: 'flex', justifyContent: 'space-between', alignItems: 'flex-start', gap: 8 }}>
                  <div>
                    <strong style={{ fontSize: 13 }}>{toast.title}</strong>
                    {toast.detail && (
                      <div style={{ fontSize: 12, color: 'var(--studio-text-2)', marginTop: 2 }}>{toast.detail}</div>
                    )}
                  </div>
                  <button
                    type="button"
                    className="studio-pill"
                    style={{ width: 22, height: 22, padding: 0 }}
                    onClick={() => setToasts((prev) => prev.filter((item) => item.id !== toast.id))}
                    aria-label="关闭提醒"
                  >
                    <X size={13} />
                  </button>
                </div>
                {toast.actions && toast.actions.length > 0 && (
                  <div style={{ display: 'flex', gap: 6, flexWrap: 'wrap' }}>
                    {toast.actions.map((action, idx) => (
                      <button
                        key={idx}
                        type="button"
                        className={`studio-pill${action.primary ? ' is-solid' : ' is-soft'}`}
                        style={{ height: 26, fontSize: 12 }}
                        onClick={() => {
                          action.onClick();
                          setToasts((prev) => prev.filter((item) => item.id !== toast.id));
                        }}
                      >
                        {action.label}
                      </button>
                    ))}
                  </div>
                )}
              </div>
            ))}
          </div>
        )}

        {/* Global Cmd+K Command Palette */}
        {cmdkOpen && (
          <div className="cmdk-backdrop" onClick={() => setCmdkOpen(false)}>
            <div className="cmdk-panel" onClick={(e) => e.stopPropagation()} role="dialog" aria-label="全局命令面板">
              <div style={{ display: 'flex', alignItems: 'center', gap: 8, padding: '12px 14px', borderBottom: '1px solid var(--studio-border)' }}>
                <Search size={16} style={{ color: 'var(--studio-text-3)' }} />
                <input
                  autoFocus
                  style={{ flex: 1, border: 'none', outline: 'none', background: 'transparent', color: 'var(--studio-text)', fontSize: 14 }}
                  placeholder="直达页面、唤起专家角色、搜项目或开始录音…"
                  value={cmdkQuery}
                  onChange={(e) => setCmdkQuery(e.target.value)}
                />
                <span style={{ fontSize: 11, color: 'var(--studio-text-3)' }}>ESC</span>
              </div>
              <div style={{ maxHeight: '55vh', overflowY: 'auto', padding: 8, display: 'flex', flexDirection: 'column', gap: 2 }}>
                {cmdkItems.map((item) => (
                  <button
                    key={item.id}
                    type="button"
                    className="studio-nav-item"
                    onClick={() => {
                      setCmdkOpen(false);
                      item.action();
                    }}
                  >
                    <span style={{ flex: 1 }}>{item.label}</span>
                    <span style={{ fontSize: 11.5, color: 'var(--studio-text-3)' }}>{item.hint}</span>
                  </button>
                ))}
                {cmdkItems.length === 0 && (
                  <div style={{ padding: 20, textAlign: 'center', fontSize: 13, color: 'var(--studio-text-3)' }}>
                    没有匹配的命令
                  </div>
                )}
              </div>
            </div>
          </div>
        )}
      </div>
    </StudioContext.Provider>
  );
}

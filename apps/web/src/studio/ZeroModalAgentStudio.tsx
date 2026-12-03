import { useEffect, useMemo, useRef, useState } from 'react';
import {
  Archive,
  ArrowRightLeft,
  BookmarkPlus,
  ChevronDown,
  ChevronUp,
  Cpu,
  FileCode2,
  FolderOpen,
  History,
  Lock,
  Mic,
  Paperclip,
  Pencil,
  Plus,
  RefreshCw,
  Send,
  SlidersHorizontal,
  Sparkles,
  Square,
  Unlock,
  X,
} from 'lucide-react';
import { text, type Page, type Row } from '../../../../packages/workbench/src/api';
import { agentNative, hasNativeBridge } from '../../../../packages/workbench/src/native';
import { navigate, useRefresh, useResource, useRoute, useRuntime } from '../../../../packages/workbench/src/runtime';
import { date, ErrorNotice, Loading, Markdown } from '../../../../packages/workbench/src/ui';
import { AGENT_FRAMEWORKS, type AgentTool } from '../agent-config';
import {
  FALLBACK_PERSONAS,
  QUICK_THINKING_CHIPS,
  useStudio,
  visualForPersona,
  type PersonaMeta,
} from './theme';

type NativeChatMessage = {
  id: string;
  role: string;
  text: string;
  createdAt?: string;
  truncated?: boolean;
  fullLength?: number;
};

type NativeAttachment = {
  id: string;
  name: string;
  path: string;
};

type NativeConversation = {
  id: string;
  title: string;
  tool: AgentTool;
  workspace?: string;
  projectID?: string | null;
  state: string;
  running?: boolean;
  archived?: boolean;
  roleName?: string | null;
  instructions?: string | null;
  options?: { model?: string; effort?: string; fullAccess?: boolean };
  updatedAt?: string;
};

type ToolCapabilities = {
  tool: string;
  installed: boolean;
  canRun?: boolean;
  model?: { value?: string | null; source?: string };
  effort?: { value?: string | null; source?: string };
  models?: Array<{ id: string; name?: string; label?: string; efforts?: string[] | null; defaultEffort?: string | null }>;
  efforts?: string[];
  canSelectModel?: boolean;
  canSelectEffort?: boolean;
  permissions?: boolean;
  notice?: string | null;
};

type HistoryItem = {
  sourceToken: string;
  sessionID?: string;
  tool?: string;
  title?: string;
  workspace?: string;
  updatedAt?: string;
};

type CLIInstallState = {
  tool: string;
  state: 'installed' | 'missing' | 'installing' | 'failed' | string;
  message?: string | null;
  command?: string;
};

export function ZeroModalAgentStudio({ cloudConnected = true }: { cloudConnected?: boolean }) {
  const { api } = useRuntime();
  const url = useRoute();
  const refresh = useRefresh();
  const studio = useStudio();
  const native = hasNativeBridge('agentSession');

  const activeConversationID = url.searchParams.get('conversation') || '';

  // Personas from backend /v1/personas (with built-in fallback for offline Mac!)
  const personasQuery = useResource<Page<Row>>(cloudConnected ? api.path('/personas?limit=50') : undefined);
  const projectsQuery = useResource<Page<Row>>(cloudConnected ? api.path('/projects') : undefined);
  const cloudSessionsQuery = useResource<Page<Row>>(cloudConnected && !native ? api.path('/agent-sessions?limit=40') : undefined);
  const cloudDetailQuery = useResource<Row>(
    cloudConnected && !native && activeConversationID ? api.path(`/agent-sessions/${activeConversationID}`) : undefined,
  );

  const personas: PersonaMeta[] = useMemo(() => {
    const items = personasQuery.data?.items ?? [];
    if (items.length === 0) return FALLBACK_PERSONAS;
    return items.map((item) => {
      const fallback = FALLBACK_PERSONAS.find((f) => f.id === item.id);
      const vis = visualForPersona(item.id, text(item, 'name'));
      return {
        id: item.id,
        name: text(item, 'name'),
        shortName: vis.shortName || text(item, 'name').slice(0, 8),
        tone: vis.tone,
        tintClass: vis.tintClass,
        badge: vis.badge,
        description: text(item, 'description'),
        core_charter: text(item, 'core_charter') || fallback?.core_charter || '',
        workflow_rules: Array.isArray(item.workflow_rules)
          ? item.workflow_rules.map(String)
          : fallback?.workflow_rules ?? [],
        recommended_thinking_effort: typeof item.recommended_thinking_effort === 'string' ? item.recommended_thinking_effort : null,
        scope: text(item, 'scope'),
        revision: typeof item.revision === 'number' ? item.revision : 1,
      };
    });
  }, [personasQuery.data]);

  const projects = projectsQuery.data?.items ?? [];

  // Native state (Mac host)
  const [nativeSessions, setNativeSessions] = useState<NativeConversation[]>([]);
  const [nativeDetail, setNativeDetail] = useState<{ conversation: NativeConversation; messages: NativeChatMessage[]; attachments: NativeAttachment[] } | null>(null);
  const [pendingAttachments, setPendingAttachments] = useState<NativeAttachment[]>([]);
  const [nativeHistory, setNativeHistory] = useState<HistoryItem[]>([]);
  const [historyNotice, setHistoryNotice] = useState<string>('');
  const [showHistoryPopover, setShowHistoryPopover] = useState(false);
  const [capabilities, setCapabilities] = useState<Record<string, ToolCapabilities>>({});
  const [capsLoading, setCapsLoading] = useState<Record<string, boolean>>({});
  const [installStates, setInstallStates] = useState<Record<string, CLIInstallState>>({});
  const [capsRefreshTick, setCapsRefreshTick] = useState(0);
  const [customModelMode, setCustomModelMode] = useState(false);
  const [renaming, setRenaming] = useState(false);
  const [renameDraft, setRenameDraft] = useState('');

  // Zero-modal composer & inline persona charter editor state
  const [selectedPersonaId, setSelectedPersonaId] = useState('builtin-architect');
  const [charterExpanded, setCharterExpanded] = useState(false);
  const [charterText, setCharterText] = useState('');
  const [activeChips, setActiveChips] = useState<string[]>([QUICK_THINKING_CHIPS[3]]);
  const [tool, setTool] = useState<AgentTool>('codex');
  const [model, setModel] = useState('');
  const [effort, setEffort] = useState('');
  const [fullAccess, setFullAccess] = useState(true);
  const [projectId, setProjectId] = useState('');
  const [workspaceToken, setWorkspaceToken] = useState('');
  const [workspaceLabel, setWorkspaceLabel] = useState('');
  const [prompt, setPrompt] = useState('');
  const [sending, setSending] = useState(false);
  const [error, setError] = useState<unknown>();
  const [handoffBanner, setHandoffBanner] = useState('');
  const [assignBusy, setAssignBusy] = useState(false);
  const streamEndRef = useRef<HTMLDivElement | null>(null);

  const selectedPersona = useMemo(
    () => personas.find((p) => p.id === selectedPersonaId) ?? personas[0] ?? FALLBACK_PERSONAS[0],
    [personas, selectedPersonaId],
  );

  // Sync charter text when switching persona (fetch full detail from /v1/personas/{id} if needed)
  useEffect(() => {
    let alive = true;
    setCharterText(selectedPersona.core_charter);
    if (cloudConnected && !selectedPersona.core_charter && selectedPersona.id) {
      void api
        .read<Row>(`/v1/personas/${selectedPersona.id}`)
        .then((detail) => {
          if (alive && typeof detail.core_charter === 'string') setCharterText(detail.core_charter);
        })
        .catch(() => undefined);
    }
    return () => {
      alive = false;
    };
  }, [selectedPersona, cloudConnected, api]);

  // Apply incoming cross-role handoff or Radar handoff!
  useEffect(() => {
    if (!studio.handoff) return;
    setSelectedPersonaId(studio.handoff.personaId);
    if (studio.handoff.prompt) setPrompt(studio.handoff.prompt);
    if (studio.handoff.projectId) setProjectId(studio.handoff.projectId);
    setHandoffBanner(studio.handoff.sourceLabel ? `已挂载来自「${studio.handoff.sourceLabel}」的上下文` : '已带入交接上下文');
    studio.clearHandoff();
  }, [studio]);

  // Load Mac native sessions & pre-fetch capabilities for all CLIs so switching is instant
  useEffect(() => {
    if (!native) return;
    let alive = true;
    const loadList = async () => {
      try {
        const res = await agentNative<{ items?: NativeConversation[]; conversations?: NativeConversation[] }>('list');
        const list = res.items ?? res.conversations ?? [];
        if (alive) setNativeSessions(list.filter((item) => !item.archived));
      } catch {
        /* ignore offline/transient */
      }
    };
    void loadList();
    const onChanged = () => void loadList();
    window.addEventListener('fde-agent-changed', onChanged);
    return () => {
      alive = false;
      window.removeEventListener('fde-agent-changed', onChanged);
    };
  }, [native]);

  // Listen & poll CLI background installation states; auto-refresh capabilities when an install finishes
  useEffect(() => {
    if (!native) return;
    let alive = true;
    const loadInstallStatus = async () => {
      try {
        const res = await agentNative<{ items?: CLIInstallState[] }>('installStatus');
        if (!alive || !Array.isArray(res.items)) return;
        setInstallStates((prev) => {
          const next: Record<string, CLIInstallState> = {};
          let newlyInstalled = false;
          for (const item of res.items!) {
            next[item.tool] = item;
            if (prev[item.tool]?.state === 'installing' && item.state === 'installed') {
              newlyInstalled = true;
            }
          }
          if (newlyInstalled) setCapsRefreshTick((n) => n + 1);
          return next;
        });
      } catch {
        /* ignore */
      }
    };
    void loadInstallStatus();
    const onCliChanged = () => {
      void loadInstallStatus();
      setCapsRefreshTick((n) => n + 1);
    };
    window.addEventListener('fde-cli-changed', onCliChanged);
    const timer = window.setInterval(() => {
      if (document.visibilityState === 'visible') void loadInstallStatus();
    }, 5000);
    return () => {
      alive = false;
      window.clearInterval(timer);
      window.removeEventListener('fde-cli-changed', onCliChanged);
    };
  }, [native]);

  async function triggerInstallCLI(targetTool: AgentTool) {
    if (!native) return;
    try {
      const res = await agentNative<CLIInstallState>('installCLI', { tool: targetTool });
      setInstallStates((prev) => ({ ...prev, [targetTool]: res }));
      studio.notify({
        title: res.state === 'installed' ? `${targetTool.toUpperCase()} 已安装就绪` : `已开始后台安装 ${targetTool.toUpperCase()}`,
        detail: res.message || undefined,
        tone: res.state === 'installed' ? 'ok' : 'info',
      });
    } catch (err) {
      setError(err);
    }
  }

  // Pre-fetch all 5 CLI capabilities on mount & whenever refresh is clicked or workspace changes
  useEffect(() => {
    if (!native) return;
    let alive = true;
    const targets: AgentTool[] = activeConversationID && nativeDetail?.conversation.tool
      ? [nativeDetail.conversation.tool]
      : AGENT_FRAMEWORKS.map((f) => f.id);

    for (const targetTool of targets) {
      setCapsLoading((prev) => ({ ...prev, [targetTool]: true }));
      void agentNative<ToolCapabilities>('capabilities', {
        tool: targetTool,
        ...(activeConversationID ? { conversationID: activeConversationID } : {}),
        ...(!activeConversationID && workspaceToken ? { workspaceToken } : {}),
      })
        .then((res) => {
          if (alive && res && typeof res.tool === 'string') {
            setCapabilities((prev) => ({ ...prev, [res.tool]: res }));
          }
        })
        .catch(() => {
          /* ignore individual probe error */
        })
        .finally(() => {
          if (alive) setCapsLoading((prev) => ({ ...prev, [targetTool]: false }));
        });
    }
    return () => {
      alive = false;
    };
  }, [native, workspaceToken, activeConversationID, nativeDetail?.conversation.tool, capsRefreshTick]);

  // Load active native conversation detail via `read`
  useEffect(() => {
    if (!native || !activeConversationID) {
      setNativeDetail(null);
      setPendingAttachments([]);
      return;
    }
    let alive = true;
    const loadDetail = async () => {
      try {
        const res = await agentNative<{
          conversation: NativeConversation;
          messages: NativeChatMessage[];
          attachments?: NativeAttachment[];
        }>('read', {
          conversationID: activeConversationID,
        });
        if (alive) {
          setNativeDetail({
            conversation: res.conversation,
            messages: res.messages ?? [],
            attachments: res.attachments ?? [],
          });
          setProjectId(res.conversation.projectID || '');
          setTool(res.conversation.tool);
          setModel(res.conversation.options?.model || '');
          setEffort(res.conversation.options?.effort || '');
          if (res.conversation.instructions) setCharterText(res.conversation.instructions);
        }
      } catch (err) {
        if (alive) setError(err);
      }
    };
    void loadDetail();
    const timer = window.setInterval(() => {
      if (document.visibilityState === 'visible') void loadDetail();
    }, 1800);
    return () => {
      alive = false;
      window.clearInterval(timer);
    };
  }, [native, activeConversationID]);

  async function handleUpdateSessionModelOrEffort(nextModel: string, nextEffort: string) {
    setModel(nextModel);
    setEffort(nextEffort);
    if (!native || !activeConversationID) return;
    try {
      await agentNative('configure', {
        conversationID: activeConversationID,
        model: nextModel,
        effort: nextEffort,
      });
      setCapsRefreshTick((n) => n + 1);
      studio.notify({
        title: '已更新本会话模型与推理配置',
        detail: `${nextModel || '继承本机默认'} · ${nextEffort || '继承默认强度'}`,
        tone: 'ok',
      });
    } catch (err) {
      setError(err);
    }
  }

  // Combine instructions capsule cleanly (core charter + toggled rule chips)
  function compiledInstructions(): string {
    const base = charterText.trim() || selectedPersona.core_charter;
    if (activeChips.length === 0) return base;
    return `${base}\n\n[本会话执行要点]\n${activeChips.map((c) => `- ${c}`).join('\n')}`;
  }

  async function pickWorkspace(): Promise<{ token: string; path: string } | null> {
    if (!native) {
      studio.notify({ title: '选择本地目录需要 Mac 客户端', detail: '当前网页端支持查看同步历史与管理项目归属', tone: 'info' });
      return null;
    }
    try {
      const picked = await agentNative<{ token?: string; path?: string }>('chooseWorkspace');
      if (picked.token && picked.path) {
        const folderName = picked.path.split('/').filter(Boolean).pop() || picked.path;
        setWorkspaceToken(picked.token);
        setWorkspaceLabel(folderName);
        return { token: picked.token, path: picked.path };
      }
      return null;
    } catch (err) {
      const msg = err instanceof Error ? err.message : String(err);
      if (!msg.includes('取消')) setError(err);
      return null;
    }
  }

  async function loadNativeHistory() {
    if (!native) return;
    const historyTool: AgentTool = tool === 'claude' || tool === 'codex' ? tool : 'codex';
    let token = workspaceToken;
    if (!token) {
      const picked = await pickWorkspace();
      if (!picked) return;
      token = picked.token;
    }
    try {
      const res = await agentNative<{ items?: HistoryItem[]; notice?: string | null }>('historyList', {
        tool: historyTool,
        workspaceToken: token,
      });
      setNativeHistory(res.items ?? []);
      setHistoryNotice(res.notice || '');
      setShowHistoryPopover(true);
    } catch (err) {
      studio.notify({ title: '扫描本机 CLI 历史失败', detail: err instanceof Error ? err.message : '请先选择工作目录并重试', tone: 'warn' });
    }
  }

  async function openDiscoveredHistory(item: HistoryItem) {
    try {
      const opened = await agentNative<NativeConversation>('historyOpen', {
        sourceToken: item.sourceToken,
        ...(projectId ? { projectID: projectId } : {}),
        fullAccess,
      });
      setShowHistoryPopover(false);
      navigate(`/agents?conversation=${opened.id}`);
    } catch (err) {
      setError(err);
    }
  }

  async function openWorkspaceFiles(subPath = '') {
    if (!native || !activeConversationID) {
      studio.notify({ title: '请先打开一个本机会话', detail: '会话绑定本地目录后即可实时浏览工作区文件', tone: 'info' });
      return;
    }
    try {
      const res = await agentNative<{ items: Array<{ name: string; path: string; directory: boolean }> }>('listFiles', {
        conversationID: activeConversationID,
        path: subPath,
      });
      studio.openDrawer({
        tab: 'files',
        fileDir: subPath,
        files: res.items ?? [],
        onNavigateDir: (nextDir) => void openWorkspaceFiles(nextDir),
        onReadFile: (filePath) => void readWorkspaceFile(filePath, subPath, res.items ?? []),
      });
    } catch (err) {
      setError(err);
    }
  }

  async function readWorkspaceFile(filePath: string, currentDir: string, items: Array<{ name: string; path: string; directory: boolean }>) {
    if (!native || !activeConversationID) return;
    try {
      const res = await agentNative<{ text: string; path: string }>('readFile', {
        conversationID: activeConversationID,
        path: filePath,
      });
      studio.openDrawer({
        tab: 'files',
        fileDir: currentDir,
        files: items,
        activeFile: { path: res.path, text: res.text },
        onNavigateDir: (nextDir) => void openWorkspaceFiles(nextDir),
        onReadFile: (nextFile) => void readWorkspaceFile(nextFile, currentDir, items),
      });
    } catch (err) {
      studio.notify({ title: '无法预览该文件', detail: err instanceof Error ? err.message : '仅支持 256 KB 以内的文本文件', tone: 'warn' });
    }
  }

  async function pickAttachments() {
    if (!native || !activeConversationID) return;
    try {
      const res = await agentNative<{ items?: NativeAttachment[] }>('chooseFiles', {
        conversationID: activeConversationID,
      });
      if (res.items && res.items.length > 0) {
        setPendingAttachments((prev) => [...prev, ...res.items!]);
      }
    } catch (err) {
      setError(err);
    }
  }

  async function handleRenameSubmit() {
    const cleaned = renameDraft.trim();
    if (!native || !activeConversationID || !cleaned) {
      setRenaming(false);
      return;
    }
    try {
      await agentNative('rename', { conversationID: activeConversationID, title: cleaned });
      setRenaming(false);
      window.dispatchEvent(new Event('fde-agent-changed'));
      studio.notify({ title: '已重命名会话', tone: 'ok' });
    } catch (err) {
      setError(err);
    }
  }

  async function handleArchiveSession() {
    if (!native || !activeConversationID) return;
    try {
      await agentNative('archive', { conversationID: activeConversationID, archived: true });
      window.dispatchEvent(new Event('fde-agent-changed'));
      studio.notify({ title: '会话已归档', detail: '可在历史记录中保留，原目录文件不受影响', tone: 'info' });
      navigate('/agents');
    } catch (err) {
      setError(err);
    }
  }

  // Zero-modal 1-click create AND send! Auto-picks local workspace if none selected yet.
  async function handleSend() {
    const body = prompt.trim();
    if (!body || sending) return;
    if (!native) {
      studio.notify({
        title: '本机 CLI 执行需在 Mac 桌面客户端进行',
        detail: '当前在浏览器中查看云端副本；你可以继续审阅历史、调整项目归属或剪藏产物。',
        tone: 'info',
      });
      return;
    }
    setSending(true);
    setError(undefined);
    try {
      let targetID = activeConversationID;
      // Only pass personaID when connected to cloud with a real backend UUID (not synthetic builtin-* IDs)
      const cloudPersonaID =
        cloudConnected && !selectedPersona.id.startsWith('builtin-') ? selectedPersona.id : undefined;

      if (!targetID) {
        let token = workspaceToken;
        if (!token) {
          const picked = await pickWorkspace();
          if (!picked) {
            setSending(false);
            return;
          }
          token = picked.token;
        }
        const created = await agentNative<NativeConversation>('create', {
          title: body.split('\n')[0].slice(0, 64) || selectedPersona.name,
          tool,
          model: model || undefined,
          effort: effort || undefined,
          fullAccess,
          projectID: projectId || undefined,
          workspaceToken: token,
          roleName: selectedPersona.name,
          ...(cloudPersonaID ? { personaID: cloudPersonaID } : {}),
          coreCharter: compiledInstructions(),
          instructions: compiledInstructions(),
          workflowRules: selectedPersona.workflow_rules,
        });
        targetID = created.id;
        window.dispatchEvent(new Event('fde-agent-changed'));
        navigate(`/agents?conversation=${targetID}`);
      } else if (charterExpanded) {
        // Hot-update mid-conversation persona charter!
        await agentNative('configure', {
          conversationID: targetID,
          roleName: selectedPersona.name,
          ...(cloudPersonaID ? { personaID: cloudPersonaID } : {}),
          coreCharter: compiledInstructions(),
          instructions: compiledInstructions(),
          workflowRules: selectedPersona.workflow_rules,
          model: model || undefined,
          effort: effort || undefined,
          projectID: projectId || undefined,
        });
      }
      await agentNative('send', {
        conversationID: targetID,
        text: body,
        ...(pendingAttachments.length > 0 ? { attachmentIDs: pendingAttachments.map((a) => a.id) } : {}),
      });
      setPrompt('');
      setPendingAttachments([]);
      setHandoffBanner('');
      setTimeout(() => streamEndRef.current?.scrollIntoView({ behavior: 'smooth' }), 120);
    } catch (err) {
      setError(err);
    } finally {
      setSending(false);
    }
  }

  async function handleStopRun() {
    if (!native || !activeConversationID) return;
    try {
      await agentNative('stop', { conversationID: activeConversationID });
      studio.notify({ title: '已请求停止当前轮次', tone: 'info' });
    } catch (err) {
      setError(err);
    }
  }

  // F04: Live project reassignment (works BOTH on Mac native AND Cloud /v1/agent-sessions/{id}/assign!)
  async function handleReassignProject(nextProjectId: string) {
    setProjectId(nextProjectId);
    if (!activeConversationID) return;
    setAssignBusy(true);
    try {
      if (native) {
        await agentNative('configure', {
          conversationID: activeConversationID,
          projectID: nextProjectId || null,
        });
      }
      if (cloudConnected) {
        await api.write(`/v1/agent-sessions/${activeConversationID}/assign`, {
          project_id: nextProjectId || null,
        }).catch(() => undefined);
      }
      studio.notify({
        title: nextProjectId ? '会话已归属到所选项目' : '会话已移回个人空间',
        detail: '后续增量同步与私人产物归属已自动联动对齐',
        tone: 'ok',
      });
      refresh();
    } catch (err) {
      setError(err);
    } finally {
      setAssignBusy(false);
    }
  }

  async function saveMessageAsArtifact(msg: NativeChatMessage) {
    if (!activeConversationID || !cloudConnected) {
      studio.openDrawer({
        tab: 'canvas',
        title: `产物预览 · ${selectedPersona.shortName}`,
        markdown: msg.text,
      });
      return;
    }
    try {
      await api.write('/v1/artifacts', {
        session_id: activeConversationID,
        message_id: msg.id,
        project_id: projectId || null,
        title: msg.text.split('\n')[0].replace(/^#+\s*/, '').slice(0, 80) || 'Agent 产物草案',
        kind: 'document',
        content: msg.text.slice(0, 99_000),
      });
      studio.notify({ title: '已固化为正式产物卡片', detail: '可在右侧抽屉继续审阅或采入项目交付', tone: 'ok' });
      studio.openDrawer({
        tab: 'canvas',
        title: msg.text.split('\n')[0].replace(/^#+\s*/, '').slice(0, 60) || '产物草案',
        subtitle: `${selectedPersona.name} 产出`,
        markdown: msg.text,
      });
    } catch (err) {
      studio.notify({ title: '暂存产物失败', detail: err instanceof Error ? err.message : '会话可能尚未同步到云端，已为你打开右侧预览', tone: 'warn' });
      studio.openDrawer({ tab: 'canvas', title: '产物预览', markdown: msg.text });
    }
  }

  function triggerCrossRoleHandoff(msg: NativeChatMessage, targetPersonaId: string) {
    const target = personas.find((p) => p.id === targetPersonaId) ?? FALLBACK_PERSONAS[1];
    navigate('/agents');
    studio.launchAgentWithHandoff({
      personaId: target.id,
      projectId: projectId || undefined,
      title: `接力：${target.shortName}`,
      sourceLabel: selectedPersona.name,
      prompt: `【来自「${selectedPersona.name}」的阶段结论交接】\n\n${msg.text.slice(0, 2000)}\n\n---\n请以「${target.name}」视角接力推进下一步：`,
    });
  }

  // Resolve messages & header info for active thread (Native or Cloud)
  const activeMessages: NativeChatMessage[] = useMemo(() => {
    if (native && nativeDetail) return nativeDetail.messages;
    const raw = cloudDetailQuery.data?.messages;
    if (Array.isArray(raw)) {
      return raw.map((m) => ({
        id: String((m as Row).id || ''),
        role: String((m as Row).role || 'assistant'),
        text: String((m as Row).text || ''),
        createdAt: typeof (m as Row).created_at === 'string' ? String((m as Row).created_at) : undefined,
      }));
    }
    return [];
  }, [native, nativeDetail, cloudDetailQuery.data]);

  const activeTitle = native
    ? nativeDetail?.conversation.title
    : cloudDetailQuery.data
      ? text(cloudDetailQuery.data, 'title')
      : undefined;
  const activeRunning = native ? Boolean(nativeDetail?.conversation.running || nativeDetail?.conversation.state === 'running') : false;

  const toolCaps = capabilities[tool];
  const availableModels = toolCaps?.models ?? [];
  const selectedModelMeta = availableModels.find((m) => m.id === (model || toolCaps?.model?.value));
  const availableEfforts =
    selectedModelMeta?.efforts ?? toolCaps?.efforts ?? ['low', 'medium', 'high', 'xhigh', 'max'];

  const allSessions = native
    ? nativeSessions
    : (cloudSessionsQuery.data?.items ?? []).map((s) => ({
        id: s.id,
        title: text(s, 'title'),
        tool: (text(s, 'agent') as AgentTool) || 'codex',
        projectID: typeof s.project_id === 'string' ? s.project_id : null,
        state: text(s, 'state'),
        roleName: text(s, 'role_name'),
        updatedAt: text(s, 'local_updated_at'),
      }));

  return (
    <div className="agent-stage" data-persona={selectedPersona.tone}>
      {/* Top Compact Session & Persona Context Bar */}
      <div
        style={{
          display: 'flex',
          alignItems: 'center',
          justifyContent: 'space-between',
          gap: 10,
          padding: '10px 18px',
          borderBottom: '1px solid var(--studio-border)',
          background: 'var(--studio-surface)',
          flexWrap: 'wrap',
        }}
      >
        <div style={{ display: 'flex', alignItems: 'center', gap: 8, flexWrap: 'wrap' }}>
          {activeConversationID ? (
            <>
              <button type="button" className="studio-pill is-soft" onClick={() => navigate('/agents')}>
                <Plus size={13} /> 新对话
              </button>
              {renaming ? (
                <form
                  style={{ display: 'inline-flex', alignItems: 'center', gap: 4 }}
                  onSubmit={(e) => {
                    e.preventDefault();
                    void handleRenameSubmit();
                  }}
                >
                  <input
                    className="input"
                    style={{ height: 28, fontSize: 13, borderRadius: 999, padding: '0 10px', width: 200 }}
                    autoFocus
                    value={renameDraft}
                    onChange={(e) => setRenameDraft(e.target.value)}
                    onKeyDown={(e) => {
                      if (e.key === 'Escape') setRenaming(false);
                    }}
                  />
                  <button type="submit" className="studio-pill is-solid" style={{ height: 26, fontSize: 11.5 }}>保存</button>
                  <button type="button" className="studio-pill" style={{ height: 26, fontSize: 11.5 }} onClick={() => setRenaming(false)}>取消</button>
                </form>
              ) : (
                <>
                  <strong style={{ fontSize: 14.5 }}>{activeTitle || '加载会话中…'}</strong>
                  {native && (
                    <button
                      type="button"
                      className="studio-pill"
                      style={{ height: 24, padding: '0 6px' }}
                      title="重命名会话"
                      onClick={() => {
                        setRenameDraft(activeTitle || '');
                        setRenaming(true);
                      }}
                    >
                      <Pencil size={12} />
                    </button>
                  )}
                </>
              )}
              <button
                type="button"
                className="studio-pill is-active"
                onClick={() => setCharterExpanded((v) => !v)}
                title="点击原地微调本会话角色主提示词"
              >
                {selectedPersona.badge} {nativeDetail?.conversation.roleName || selectedPersona.shortName}
                {charterExpanded ? <ChevronUp size={13} /> : <ChevronDown size={13} />}
              </button>
            </>
          ) : (
            <span style={{ fontSize: 13.5, fontWeight: 600, display: 'inline-flex', alignItems: 'center', gap: 6 }}>
              <Sparkles size={15} style={{ color: 'var(--studio-accent)' }} /> 零弹窗角色主舞台
            </span>
          )}
        </div>

        <div style={{ display: 'flex', alignItems: 'center', gap: 8, position: 'relative', flexWrap: 'wrap' }}>
          {native && activeConversationID && (
            <>
              <select
                className="select"
                style={{ width: 'auto', height: 28, borderRadius: 999, fontSize: 12, padding: '0 10px' }}
                value={model}
                disabled={activeRunning}
                onChange={(e) => void handleUpdateSessionModelOrEffort(e.target.value, effort)}
                aria-label="当前会话模型"
              >
                <option value="">模型：{toolCaps?.model?.value || '继承本机'}</option>
                {availableModels.map((m) => (
                  <option key={m.id} value={m.id}>{m.name || m.label || m.id}</option>
                ))}
              </select>
              <select
                className="select"
                style={{ width: 'auto', height: 28, borderRadius: 999, fontSize: 12, padding: '0 10px' }}
                value={effort}
                disabled={activeRunning}
                onChange={(e) => void handleUpdateSessionModelOrEffort(model, e.target.value)}
                aria-label="当前会话推理强度"
              >
                <option value="">强度：{toolCaps?.effort?.value || '继承'}</option>
                {availableEfforts.map((level) => (
                  <option key={level} value={level}>{level}</option>
                ))}
              </select>
              <button type="button" className="studio-pill is-soft" onClick={() => void openWorkspaceFiles('')}>
                <FileCode2 size={13} /> 工作区文件
              </button>
              <button type="button" className="studio-pill" title="归档此会话" onClick={() => void handleArchiveSession()}>
                <Archive size={13} /> 归档
              </button>
            </>
          )}
          {/* F04 Live Project Assignment Selector */}
          {projects.length > 0 && (
            <select
              className="select"
              style={{ width: 'auto', height: 30, borderRadius: 999, fontSize: 12, padding: '0 10px' }}
              value={projectId}
              disabled={assignBusy}
              onChange={(e) => void handleReassignProject(e.target.value)}
              aria-label="会话归属项目"
            >
              <option value="">个人空间（可随时归项目）</option>
              {projects.map((proj) => (
                <option key={proj.id} value={proj.id}>
                  📁 {text(proj, 'name')}
                </option>
              ))}
            </select>
          )}

          {native && (
            <button type="button" className="studio-pill is-soft" onClick={() => void loadNativeHistory()}>
              <History size={13} /> 本机 CLI 历史
            </button>
          )}

          {showHistoryPopover && (
            <div className="studio-popover">
              <div style={{ display: 'flex', justifyContent: 'space-between', alignItems: 'center', marginBottom: 8 }}>
                <strong style={{ fontSize: 13 }}>本机既有 CLI 历史（Claude / Codex）</strong>
                <button type="button" className="studio-pill" style={{ height: 24 }} onClick={() => setShowHistoryPopover(false)}>关闭</button>
              </div>
              {historyNotice && (
                <p style={{ fontSize: 11.5, color: 'var(--studio-text-3)', margin: '0 0 8px' }}>{historyNotice}</p>
              )}
              {nativeHistory.length === 0 ? (
                <p style={{ fontSize: 12.5, color: 'var(--studio-text-3)', margin: 0 }}>未在该目录下扫描到可续接的本机 CLI 历史会话。</p>
              ) : (
                <div style={{ display: 'flex', flexDirection: 'column', gap: 6 }}>
                  {nativeHistory.slice(0, 15).map((item) => (
                    <button
                      key={item.sourceToken}
                      type="button"
                      className="studio-nav-item"
                      style={{ border: '1px solid var(--studio-border)' }}
                      onClick={() => void openDiscoveredHistory(item)}
                    >
                      <span style={{ flex: 1, fontSize: 12.5, overflow: 'hidden', textOverflow: 'ellipsis', whiteSpace: 'nowrap' }}>
                        {item.title || item.sessionID || '已有 CLI 会话'}
                      </span>
                      <span style={{ fontSize: 11, color: 'var(--studio-text-3)' }}>{item.tool}</span>
                    </button>
                  ))}
                </div>
              )}
            </div>
          )}
        </div>
      </div>

      <ErrorNotice error={error || cloudDetailQuery.error} />

      {/* Collapsible Inline Editable Main Prompt Charter (works both before creation & mid-chat!) */}
      {charterExpanded && (
        <div style={{ padding: '12px 20px', borderBottom: '1px solid var(--studio-border)', background: 'var(--studio-bg-soft)' }}>
          <div className="persona-capsule">
            <div style={{ display: 'flex', justifyContent: 'space-between', alignItems: 'center', gap: 8 }}>
              <strong style={{ fontSize: 12.5 }}>
                {selectedPersona.badge} {selectedPersona.name} · 提示词
              </strong>
              <span style={{ fontSize: 11, color: 'var(--studio-text-3)' }}>
                ~{Math.max(40, Math.round(charterText.length / 2))} tokens
              </span>
            </div>
            <textarea
              className="textarea"
              rows={3}
              style={{ borderRadius: 12, fontSize: 12.5, lineHeight: 1.55, background: 'var(--studio-surface)' }}
              value={charterText}
              onChange={(e) => setCharterText(e.target.value)}
            />
            <div style={{ display: 'flex', gap: 6, flexWrap: 'wrap' }}>
              {QUICK_THINKING_CHIPS.map((chip) => {
                const on = activeChips.includes(chip);
                return (
                  <button
                    key={chip}
                    type="button"
                    className={`studio-pill${on ? ' is-solid' : ' is-soft'}`}
                    style={{ height: 25, fontSize: 11.5 }}
                    onClick={() => setActiveChips((prev) => (on ? prev.filter((c) => c !== chip) : [...prev, chip]))}
                  >
                    {on ? '✓ ' : '+ '}
                    {chip}
                  </button>
                );
              })}
            </div>
          </div>
        </div>
      )}

      {/* Main Content: Ultra-Compact Zero-Modal Stage OR Active Thread */}
      {!activeConversationID ? (
        <div className="agent-welcome" style={{ gap: 14, paddingTop: 22 }}>
          {/* Unified CLI Switcher Pill Row */}
          <div style={{ display: 'flex', justifyContent: 'center', gap: 6, flexWrap: 'wrap' }}>
            {AGENT_FRAMEWORKS.map((fw) => {
              const caps = capabilities[fw.id];
              const inst = installStates[fw.id];
              const installed = inst?.state === 'installed' || (caps ? caps.installed : undefined);
              const installing = inst?.state === 'installing';
              return (
                <button
                  key={fw.id}
                  type="button"
                  className={`studio-pill${tool === fw.id ? ' is-solid' : ' is-soft'}`}
                  onClick={() => {
                    setTool(fw.id);
                    setModel('');
                    setEffort('');
                    setCustomModelMode(false);
                  }}
                  title={inst?.message || caps?.notice || fw.hint}
                  style={{ opacity: installed === false && !installing && tool !== fw.id ? 0.55 : 1 }}
                >
                  <Cpu size={13} /> {fw.name}
                  {native && installed === true && (
                    <span
                      style={{
                        width: 6,
                        height: 6,
                        borderRadius: 999,
                        background: tool === fw.id ? '#86efac' : '#10b981',
                      }}
                      title="本机已安装"
                    />
                  )}
                  {native && installing && (
                    <span style={{ fontSize: 10.5, color: tool === fw.id ? '#fde68a' : '#d97706' }}>安装中…</span>
                  )}
                  {native && !installing && installed === false && (
                    <span style={{ fontSize: 10.5, opacity: 0.78 }}>未装</span>
                  )}
                </button>
              );
            })}
          </div>

          {handoffBanner && (
            <div className="lively-card tint-amber" style={{ padding: '7px 12px', fontSize: 12, display: 'flex', justifyContent: 'space-between', alignItems: 'center' }}>
              <span>✨ {handoffBanner}</span>
              <button type="button" className="studio-pill" style={{ height: 22 }} onClick={() => setHandoffBanner('')}>关闭</button>
            </div>
          )}

          {/* Central Composer with Compact Inline Role Pills (No giant 6-card wall!) */}
          <div className="agent-composer-shell">
            <div style={{ display: 'flex', alignItems: 'center', justifyContent: 'space-between', gap: 6, flexWrap: 'wrap' }}>
              <div style={{ display: 'flex', gap: 5, flexWrap: 'wrap' }}>
                {personas.map((persona) => {
                  const active = persona.id === selectedPersonaId;
                  return (
                    <button
                      key={persona.id}
                      type="button"
                      className={`studio-pill${active ? ' is-active' : ' is-soft'}`}
                      style={{ height: 25, fontSize: 11.5, padding: '0 8px' }}
                      onClick={() => setSelectedPersonaId(persona.id)}
                      title={persona.description}
                    >
                      {persona.badge} {persona.shortName}
                    </button>
                  );
                })}
                <button
                  type="button"
                  className={`studio-pill${charterExpanded ? ' is-solid' : ''}`}
                  style={{ height: 25, fontSize: 11.5, padding: '0 8px' }}
                  onClick={() => setCharterExpanded((v) => !v)}
                  title="展开微调角色主提示词"
                >
                  <SlidersHorizontal size={11} /> 提示词
                </button>
              </div>
              <div style={{ display: 'flex', alignItems: 'center', gap: 5 }}>
                <span style={{ fontSize: 11.5, color: toolCaps && !toolCaps.installed && installStates[tool]?.state !== 'installing' ? '#dc2626' : 'var(--studio-text-3)' }}>
                  {installStates[tool]?.state === 'installing'
                    ? '后台安装中…'
                    : capsLoading[tool]
                      ? '同步中…'
                      : toolCaps
                        ? toolCaps.installed
                          ? toolCaps.model?.value
                            ? `${toolCaps.model.value}${toolCaps.effort?.value ? ` · ${toolCaps.effort.value}` : ''}`
                            : '就绪'
                          : `未安装 ${tool.toUpperCase()}`
                        : ''}
                </span>
                {native && toolCaps && !toolCaps.installed && installStates[tool]?.state !== 'installing' && (
                  <button
                    type="button"
                    className="studio-pill is-solid"
                    style={{ height: 22, padding: '0 8px', fontSize: 11 }}
                    onClick={() => void triggerInstallCLI(tool)}
                  >
                    后台安装
                  </button>
                )}
                {native && (
                  <button
                    type="button"
                    className="studio-pill"
                    style={{ height: 22, padding: '0 6px', fontSize: 11 }}
                    disabled={Boolean(capsLoading[tool])}
                    onClick={() => setCapsRefreshTick((n) => n + 1)}
                    title="重新读取本机 CLI 模型与强度"
                  >
                    <RefreshCw size={11} className={capsLoading[tool] ? 'spin' : undefined} />
                  </button>
                )}
              </div>
            </div>

            <textarea
              className="agent-composer-input"
              rows={3}
              placeholder={`输入任务给 ${selectedPersona.name}（Enter 立即创建并发送，Shift+Enter 换行）…`}
              value={prompt}
              onChange={(e) => setPrompt(e.target.value)}
              onKeyDown={(e) => {
                if (e.key === 'Enter' && !e.shiftKey && !e.nativeEvent.isComposing) {
                  e.preventDefault();
                  void handleSend();
                }
              }}
            />

            {/* Bottom Compact Pill Controls */}
            <div style={{ display: 'flex', alignItems: 'center', justifyContent: 'space-between', gap: 8, flexWrap: 'wrap' }}>
              <div style={{ display: 'flex', alignItems: 'center', gap: 6, flexWrap: 'wrap' }}>
                <button type="button" className="studio-pill is-soft" style={{ height: 28, fontSize: 12 }} onClick={() => void pickWorkspace()}>
                  <FolderOpen size={13} /> {workspaceLabel || '选本地目录'}
                </button>
                {customModelMode ? (
                  <span style={{ display: 'inline-flex', alignItems: 'center', gap: 4 }}>
                    <input
                      className="input"
                      style={{ width: 170, height: 28, borderRadius: 999, fontSize: 12, padding: '0 10px' }}
                      placeholder="输入模型 ID"
                      value={model}
                      onChange={(e) => setModel(e.target.value)}
                    />
                    <button
                      type="button"
                      className="studio-pill"
                      style={{ height: 26, padding: '0 6px', fontSize: 11 }}
                      onClick={() => {
                        setCustomModelMode(false);
                        setModel('');
                      }}
                    >
                      列表
                    </button>
                  </span>
                ) : (
                  <select
                    className="select"
                    style={{ width: 'auto', height: 28, borderRadius: 999, fontSize: 12, padding: '0 10px' }}
                    value={model}
                    onChange={(e) => {
                      if (e.target.value === '__custom__') {
                        setCustomModelMode(true);
                        setModel('');
                      } else {
                        setModel(e.target.value);
                      }
                    }}
                    aria-label="模型选择"
                  >
                    <option value="">模型：{toolCaps?.model?.value || '继承本机'}</option>
                    {availableModels.map((m) => (
                      <option key={m.id} value={m.id}>{m.name || m.label || m.id}</option>
                    ))}
                    <option value="__custom__">手动填写模型 ID…</option>
                  </select>
                )}
                <select
                  className="select"
                  style={{ width: 'auto', height: 28, borderRadius: 999, fontSize: 12, padding: '0 10px' }}
                  value={effort}
                  onChange={(e) => setEffort(e.target.value)}
                  aria-label="推理强度"
                >
                  <option value="">强度：{toolCaps?.effort?.value || '继承'}</option>
                  {availableEfforts.map((level) => (
                    <option key={level} value={level}>{level}</option>
                  ))}
                </select>
                <button
                  type="button"
                  className={`studio-pill${fullAccess ? ' is-active' : ' is-soft'}`}
                  style={{ height: 28, fontSize: 12 }}
                  onClick={() => setFullAccess((v) => !v)}
                  title="仅作用于当前会话"
                >
                  {fullAccess ? <Unlock size={12} /> : <Lock size={12} />}
                  {fullAccess ? '完全访问' : '逐项确认'}
                </button>
              </div>

              <button
                type="button"
                className="studio-pill is-solid"
                style={{ height: 32, padding: '0 16px' }}
                disabled={!prompt.trim() || sending}
                onClick={() => void handleSend()}
              >
                <Send size={13} /> {sending ? '启动中…' : '发送'}
              </button>
            </div>
          </div>

          {/* Recent Sessions Quick Resume (Now immediately visible above the fold!) */}
          {allSessions.length > 0 && (
            <div>
              <div style={{ fontSize: 12, fontWeight: 600, color: 'var(--studio-text-3)', marginBottom: 8 }}>
                继续近期会话
              </div>
              <div style={{ display: 'grid', gridTemplateColumns: 'repeat(auto-fill, minmax(240px, 1fr))', gap: 8 }}>
                {allSessions.slice(0, 6).map((s) => (
                  <button
                    key={s.id}
                    type="button"
                    className="lively-card is-clickable"
                    style={{ textAlign: 'left', padding: '10px 12px' }}
                    onClick={() => navigate(`/agents?conversation=${s.id}`)}
                  >
                    <div style={{ fontSize: 13, fontWeight: 600, overflow: 'hidden', textOverflow: 'ellipsis', whiteSpace: 'nowrap' }}>
                      {s.title}
                    </div>
                    <div style={{ fontSize: 11.5, color: 'var(--studio-text-3)', marginTop: 3 }}>
                      {s.tool} · {s.roleName || '协作'} {s.updatedAt ? `· ${date(s.updatedAt)}` : ''}
                    </div>
                  </button>
                ))}
              </div>
            </div>
          )}
        </div>
      ) : (
        /* Active Thread with Left Message Anchor Minimap + Compact Collapsible Tool Capsules + Cross-Role Handoff */
        <>
          <div className="agent-thread-layout">
            <nav className="agent-minimap" aria-label="消息节点定位条">
              {activeMessages.map((msg, idx) => (
                <button
                  key={msg.id || idx}
                  type="button"
                  className={`minimap-dot${msg.role === 'user' ? ' is-user' : ''}`}
                  title={`${msg.role === 'user' ? '我' : 'Agent'}：${msg.text.slice(0, 60)}`}
                  onClick={() => document.getElementById(`msg-${msg.id}`)?.scrollIntoView({ behavior: 'smooth', block: 'center' })}
                />
              ))}
            </nav>

            <div className="agent-stream">
              {!native && cloudDetailQuery.isPending && <Loading />}
              {activeMessages.map((msg, idx) => {
                if (msg.role === 'tool') {
                  const firstLine = msg.text.split('\n')[0] || '工具调用';
                  return (
                    <details key={msg.id || idx} id={`msg-${msg.id}`} className="chat-bubble is-tool">
                      <summary style={{ cursor: 'pointer', fontWeight: 500 }}>
                        ⚡ {firstLine}
                      </summary>
                      <pre style={{ margin: '8px 0 0', fontSize: 11.5, whiteSpace: 'pre-wrap', overflowX: 'auto' }}>
                        {msg.text}
                      </pre>
                    </details>
                  );
                }
                const isUser = msg.role === 'user';
                return (
                  <div
                    key={msg.id || idx}
                    id={`msg-${msg.id}`}
                    className={`chat-bubble ${isUser ? 'is-user' : 'is-assistant'}`}
                  >
                    {isUser ? (
                      <div style={{ whiteSpace: 'pre-wrap' }}>{msg.text}</div>
                    ) : (
                      <>
                        <Markdown>{msg.text}</Markdown>
                        {msg.truncated && (
                          <div style={{ marginTop: 8, fontSize: 12, color: '#d97706' }}>
                            ⚠️ 本条输出较长（原始共 {msg.fullLength ?? '?'} 字符），完整原件已安全留存在本机。
                          </div>
                        )}
                        {/* Artifact Adoption + Cross-Role Handoff Bar */}
                        <div style={{ display: 'flex', gap: 6, flexWrap: 'wrap', marginTop: 10, paddingTop: 8, borderTop: '1px solid var(--studio-border)' }}>
                          <button type="button" className="studio-pill is-soft" style={{ height: 26, fontSize: 11.5 }} onClick={() => void saveMessageAsArtifact(msg)}>
                            <BookmarkPlus size={12} /> 存为产物 / 右侧审阅
                          </button>
                          <button
                            type="button"
                            className="studio-pill is-soft"
                            style={{ height: 26, fontSize: 11.5 }}
                            onClick={() => triggerCrossRoleHandoff(msg, selectedPersonaId === 'builtin-architect' ? 'builtin-builder' : 'builtin-architect')}
                          >
                            <ArrowRightLeft size={12} /> 交接给{selectedPersonaId === 'builtin-architect' ? '全栈实现师' : '首席架构师'}
                          </button>
                          <button
                            type="button"
                            className="studio-pill is-soft"
                            style={{ height: 26, fontSize: 11.5 }}
                            onClick={() => triggerCrossRoleHandoff(msg, 'builtin-red-team')}
                          >
                            🔍 红队审计
                          </button>
                        </div>
                      </>
                    )}
                  </div>
                );
              })}
              <div ref={streamEndRef} />
            </div>
          </div>

          {/* Bottom Sticky Thread Composer */}
          <div style={{ padding: '10px 18px 14px', borderTop: '1px solid var(--studio-border)', background: 'var(--studio-bg)' }}>
            <div className="agent-composer-shell" style={{ maxWidth: 820, margin: '0 auto' }}>
              {pendingAttachments.length > 0 && (
                <div style={{ display: 'flex', gap: 6, flexWrap: 'wrap' }}>
                  {pendingAttachments.map((att) => (
                    <span key={att.id} className="studio-pill is-soft" style={{ height: 24, fontSize: 11.5 }}>
                      <Paperclip size={11} /> {att.name}
                      <button
                        type="button"
                        style={{ background: 'none', border: 'none', padding: 0, cursor: 'pointer', color: 'inherit', display: 'inline-flex' }}
                        onClick={() => setPendingAttachments((prev) => prev.filter((item) => item.id !== att.id))}
                        aria-label={`移除附件 ${att.name}`}
                      >
                        <X size={11} />
                      </button>
                    </span>
                  ))}
                </div>
              )}
              <textarea
                className="agent-composer-input"
                rows={2}
                style={{ minHeight: 38 }}
                placeholder={native ? '继续追问或补充指令（Enter 发送）…' : '网页端只读查看云端历史；请在 Mac 客户端继续发送本机 CLI 指令'}
                value={prompt}
                disabled={!native}
                onChange={(e) => setPrompt(e.target.value)}
                onKeyDown={(e) => {
                  if (e.key === 'Enter' && !e.shiftKey && !e.nativeEvent.isComposing) {
                    e.preventDefault();
                    void handleSend();
                  }
                }}
              />
              <div style={{ display: 'flex', alignItems: 'center', justifyContent: 'space-between', gap: 8 }}>
                <div style={{ display: 'flex', gap: 6, flexWrap: 'wrap' }}>
                  <button type="button" className="studio-pill is-soft" style={{ height: 28, fontSize: 12 }} onClick={() => setCharterExpanded((v) => !v)}>
                    <SlidersHorizontal size={12} /> 调整主提示词
                  </button>
                  {native && (
                    <button type="button" className="studio-pill is-soft" style={{ height: 28, fontSize: 12 }} onClick={() => void pickAttachments()}>
                      <Paperclip size={12} /> 添加附件
                    </button>
                  )}
                  <button
                    type="button"
                    className="studio-pill is-soft"
                    style={{ height: 28, fontSize: 12 }}
                    onClick={() => studio.notify({ title: '语音输入提示', detail: '可在顶部采集岛直接录音，或使用 macOS 听写快捷键输入', tone: 'info' })}
                  >
                    <Mic size={12} /> 听写
                  </button>
                </div>
                <div style={{ display: 'flex', gap: 6 }}>
                  {activeRunning && (
                    <button type="button" className="studio-pill is-danger" style={{ height: 30 }} onClick={() => void handleStopRun()}>
                      <Square size={12} /> 停止
                    </button>
                  )}
                  <button
                    type="button"
                    className="studio-pill is-solid"
                    style={{ height: 30, padding: '0 14px' }}
                    disabled={!native || !prompt.trim() || sending}
                    onClick={() => void handleSend()}
                  >
                    <Send size={13} /> 发送
                  </button>
                </div>
              </div>
            </div>
          </div>
        </>
      )}
    </div>
  );
}

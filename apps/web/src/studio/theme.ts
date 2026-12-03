import { createContext, useContext } from 'react';

export type PersonaTone = 'strategist' | 'architect' | 'fde' | 'builder' | 'redteam' | 'general';

export type PersonaMeta = {
  id: string;
  name: string;
  shortName: string;
  tone: PersonaTone;
  tintClass: string;
  badge: string;
  description: string;
  core_charter: string;
  workflow_rules: string[];
  recommended_thinking_effort?: string | null;
  scope?: string;
  revision?: number;
};

export const PERSONA_VISUALS: Record<string, { tone: PersonaTone; tintClass: string; badge: string; shortName: string }> = {
  'builtin-strategist': { tone: 'strategist', tintClass: 'tint-amber', badge: '🧭', shortName: '战略规划师' },
  'builtin-architect': { tone: 'architect', tintClass: 'tint-blue', badge: '🏛️', shortName: '系统架构师' },
  'builtin-fde': { tone: 'fde', tintClass: 'tint-rose', badge: '🎯', shortName: '需求拆解官' },
  'builtin-builder': { tone: 'builder', tintClass: 'tint-emerald', badge: '⚡', shortName: '全栈实现师' },
  'builtin-red-team': { tone: 'redteam', tintClass: 'tint-violet', badge: '🔍', shortName: '红队审计官' },
  'builtin-general': { tone: 'general', tintClass: 'tint-blue', badge: '✨', shortName: '通用助手' },
};

export const FALLBACK_PERSONAS: PersonaMeta[] = [
  {
    id: 'builtin-strategist',
    name: '企业战略规划师',
    shortName: '战略规划师',
    tone: 'strategist',
    tintClass: 'tint-amber',
    badge: '🧭',
    description: '从付费痛点、利润池与资源取舍形成可验证的战略。',
    core_charter:
      '从谁为哪个真实痛点付费、价值如何兑现和利润留在哪里出发，以终局倒推战略。每个方向交代不做什么、资源机会成本和证伪条件。背景不足时最多提出三个关键问题；先呈现一页论断和选项，重大方向确认后再展开。',
    workflow_rules: [
      '先追问 ≤3 个直击商业假设的问题',
      '输出可行选项与不做事项对比表',
      '严格区分 [事实依据] 与 [待验假设]',
    ],
    recommended_thinking_effort: 'high',
    scope: 'builtin',
  },
  {
    id: 'builtin-architect',
    name: '首席系统架构师',
    shortName: '系统架构师',
    tone: 'architect',
    tintClass: 'tint-blue',
    badge: '🏛️',
    description: '以边界、数据所有权和演进成本选择最小充分架构。',
    core_charter:
      '先读真实代码与接口合同，确认团队、存量系统、延迟、一致性和运维约束，再划模块职责与数据所有权。以最小充分复杂度解决问题；重大结构选择给出两到三个可行选项及开发、演进、维护代价。',
    workflow_rules: [
      '先扫描现有代码边界与接口合同',
      '给出 2-3 套架构取舍矩阵及推荐项',
      '先画数据流与边界图再落细节',
    ],
    recommended_thinking_effort: 'high',
    scope: 'builtin',
  },
  {
    id: 'builtin-fde',
    name: 'FDE 驻场需求拆解官',
    shortName: '需求拆解官',
    tone: 'fde',
    tintClass: 'tint-rose',
    badge: '🎯',
    description: '从客户口语和会议证据提炼业务闭环与可验收交付切片。',
    core_charter:
      '穿透客户提出的按钮，追到实际业务任务、参与者、输入输出与当前卡点。绑定录音时间戳或文档页码，区分已确认范围和假设；主动找异常分支、权限边界及验收歧义。',
    workflow_rules: [
      '逐条绑定原始录音时间点或页码锚点',
      '按阻塞度排序输出待澄清问题清单',
      '拆出最小可验收业务交付切片',
    ],
    recommended_thinking_effort: 'high',
    scope: 'builtin',
  },
  {
    id: 'builtin-builder',
    name: '精益全栈实现师',
    shortName: '全栈实现师',
    tone: 'builder',
    tintClass: 'tint-emerald',
    badge: '⚡',
    description: '复用现有模式，打通真实数据流，验证受影响的关键链路。',
    core_charter:
      '先核对相关实现、消费者和工作区改动，用三到五行说明落点后执行。复用仓库模式和标准工具，以最小修改打通真实数据流，避免死代码和过度抽象；完成后运行受影响链路验证。',
    workflow_rules: [
      '动笔前给 3-5 行改动落点清单',
      '复用现有模式与合同，拒绝冗余抽象',
      '跑完关键验证并挂载预览供点验',
    ],
    recommended_thinking_effort: 'medium',
    scope: 'builtin',
  },
  {
    id: 'builtin-red-team',
    name: '魔鬼审计官 / 红队评审',
    shortName: '红队审计官',
    tone: 'redteam',
    tintClass: 'tint-violet',
    badge: '🔍',
    description: '从可复现触发条件找出逻辑、权限、并发和维护风险。',
    core_charter:
      '以证伪为目标审查商业判断、系统边界与代码，优先寻找权限绕过、数据损坏、并发重试和断网恢复问题。按 P0/P1/P2 给出触发条件、位置证据与最小修复建议。',
    workflow_rules: [
      '先查跨身份、跨项目与并发重放边界',
      '按 P0/P1/P2 给出触发条件与证据位置',
      '没有证据不编造问题，单列检查盲区',
    ],
    recommended_thinking_effort: 'high',
    scope: 'builtin',
  },
  {
    id: 'builtin-general',
    name: '通用协作助手',
    shortName: '通用助手',
    tone: 'general',
    tintClass: 'tint-blue',
    badge: '✨',
    description: '围绕当前目标推进，按风险选择分析和验证深度。',
    core_charter:
      '先明确目标、已有事实和验收条件，在授权范围内持续推进。区分事实、推断和待验证假设，用最小充分方案完成工作。',
    workflow_rules: ['先读与当前任务直接相关的来源', '交付结果、依据及未验证边界'],
    recommended_thinking_effort: null,
    scope: 'builtin',
  },
];

export const QUICK_THINKING_CHIPS = [
  '先问清关键假设再给方案',
  '输出 2-3 套选项取舍对比表',
  '每条结论附原始来源锚点',
  '自动挂载当前项目活态简报',
];

export function visualForPersona(id?: string | null, name?: string | null) {
  if (id && PERSONA_VISUALS[id]) return PERSONA_VISUALS[id];
  const lower = (name || '').toLowerCase();
  if (lower.includes('战略') || lower.includes('strateg')) return PERSONA_VISUALS['builtin-strategist'];
  if (lower.includes('架构') || lower.includes('arch')) return PERSONA_VISUALS['builtin-architect'];
  if (lower.includes('需求') || lower.includes('fde')) return PERSONA_VISUALS['builtin-fde'];
  if (lower.includes('实现') || lower.includes('开发') || lower.includes('build')) return PERSONA_VISUALS['builtin-builder'];
  if (lower.includes('审计') || lower.includes('红队') || lower.includes('审查')) return PERSONA_VISUALS['builtin-red-team'];
  return PERSONA_VISUALS['builtin-general'];
}

export type DrawerTab = 'canvas' | 'files' | 'browser' | 'audio';

export type DrawerPayload = {
  tab: DrawerTab;
  title?: string;
  subtitle?: string;
  markdown?: string;
  bilingualMarkdown?: string;
  aiSummary?: string;
  sourceUrl?: string;
  entryId?: string;
  audioUrl?: string;
  markers?: Array<{ label: string; seconds: number }>;
  projectId?: string;
  files?: Array<{ name?: string; path: string; directory?: boolean; status?: string; diff?: string }>;
  fileDir?: string;
  activeFile?: { path: string; text: string };
  onNavigateDir?: (path: string) => void;
  onReadFile?: (path: string) => void;
  previewUrl?: string;
  onAdoptProject?: () => void;
  onHandoffAgent?: (personaId: string) => void;
};

export type ScratchpadDraft = {
  title: string;
  body: string;
  projectId?: string;
  materialId?: string;
  revision?: number;
};

export type AgentHandoffDraft = {
  personaId: string;
  prompt: string;
  projectId?: string;
  title?: string;
  sourceLabel?: string;
};

export type StudioToast = {
  id: string;
  title: string;
  detail?: string;
  tone?: 'info' | 'ok' | 'warn';
  actions?: Array<{ label: string; primary?: boolean; onClick: () => void }>;
};

export type StudioContextValue = {
  theme: 'light' | 'dark';
  toggleTheme: () => void;
  drawerOpen: boolean;
  drawer: DrawerPayload;
  openDrawer: (payload: DrawerPayload) => void;
  closeDrawer: () => void;
  scratchpadOpen: boolean;
  setScratchpadOpen: (open: boolean) => void;
  openScratchpadWith: (draft: ScratchpadDraft) => void;
  openExternalUrl: (url: string) => void;
  openCmdK: () => void;
  notify: (toast: Omit<StudioToast, 'id'>) => void;
  handoff: AgentHandoffDraft | null;
  launchAgentWithHandoff: (draft: AgentHandoffDraft) => void;
  clearHandoff: () => void;
};

export const StudioContext = createContext<StudioContextValue | null>(null);

export function useStudio() {
  const ctx = useContext(StudioContext);
  if (!ctx) throw new Error('useStudio must be used inside StudioShell');
  return ctx;
}

export function applyDocumentTheme(theme: 'light' | 'dark') {
  document.documentElement.setAttribute('data-theme', theme);
  const meta = document.querySelector('meta[name="color-scheme"]');
  if (meta) meta.setAttribute('content', theme);
}

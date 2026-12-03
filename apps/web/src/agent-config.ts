export type AgentTool = 'claude' | 'codex' | 'antigravity' | 'dsh' | 'piagent';
export type AgentFramework = {
  id: AgentTool;
  name: string;
  model: boolean;
  efforts: readonly string[];
  permissions: boolean;
  hint: string;
};

// Names and explanatory copy only. Selectable model/effort values and resolved
// workspace configuration always come from the native capabilities operation.
export const AGENT_FRAMEWORKS: readonly AgentFramework[] = [
  { id: 'claude', name: 'Claude Code', model: true, efforts: [], permissions: true, hint: '使用本机 Claude 登录与模型配置。' },
  { id: 'codex', name: 'Codex', model: true, efforts: [], permissions: true, hint: '使用本机 Codex 登录与模型配置。' },
  { id: 'antigravity', name: 'Antigravity', model: true, efforts: [], permissions: true, hint: '使用本机 agy；可用推理强度取决于所选模型。' },
  { id: 'dsh', name: 'DSH', model: true, efforts: [], permissions: true, hint: '使用本机 DSH（~/.dsh/settings.yaml）与官方 ACP 通道。' },
  { id: 'piagent', name: 'Pi Agent', model: true, efforts: [], permissions: false, hint: '沿用 Pi 的工具权限与本机配置；这里不额外切换权限。' },
];
export const frameworkFor = (id: string) => AGENT_FRAMEWORKS.find(item => item.id === id);

export type RolePreset = { id: string; name: string; instructions: string };
export const BUILTIN_ROLES: readonly RolePreset[] = [
  { id: 'general', name: '通用', instructions: '' },
  { id: 'meeting', name: '会议整理', instructions: '帮助我整理会议资料，分清已确认事实、待确认问题、决定与行动项。保留负责人和时间；原文没有的信息不要补写。' },
  { id: 'requirements', name: '需求分析', instructions: '围绕使用场景分析需求，区分目标、约束、范围和验收条件。先指出影响实现的关键缺口，保持方案简单、可执行。' },
  { id: 'development', name: '开发实现', instructions: '先理解现有实现，再完成当前任务。沿用项目约定，保护无关改动，只做与改动风险相称的验证，并说明完成内容和限制。' },
  { id: 'review', name: '代码审查', instructions: '审查指定改动，优先找可复现的正确性、数据和权限问题。给出具体位置、触发条件与建议；区分已验证事实和待验证推断。' },
  { id: 'writing', name: '内容编辑', instructions: '帮助我整理和编辑内容，保留事实和原意，使用清楚、自然的表达。根据读者与用途调整结构，不虚构材料或来源。' },
];
export function readPersonalRoles(key: string): RolePreset[] {
  try {
    const value: unknown = JSON.parse(localStorage.getItem(key) || '[]');
    if (!Array.isArray(value)) return [];
    return value.filter((item): item is RolePreset => !!item && typeof item === 'object'
      && typeof item.id === 'string' && item.id.startsWith('personal-')
      && typeof item.name === 'string' && item.name.length <= 40
      && typeof item.instructions === 'string' && item.instructions.length <= 5000).slice(0, 8);
  } catch { return []; }
}

type RecognitionResult = { isFinal: boolean; 0: { transcript: string } };
type RecognitionEvent = { resultIndex: number; results: { length: number; [index: number]: RecognitionResult } };
export type SpeechRecognitionHandle = {
  lang: string; continuous: boolean; interimResults: boolean;
  onresult: ((event: RecognitionEvent) => void) | null;
  onerror: ((event: { error: string }) => void) | null;
  onend: (() => void) | null;
  start(): void; stop(): void; abort(): void;
};
type RecognitionConstructor = new () => SpeechRecognitionHandle;
export function speechRecognition() {
  const host = window as Window & { SpeechRecognition?: RecognitionConstructor; webkitSpeechRecognition?: RecognitionConstructor };
  return host.SpeechRecognition || host.webkitSpeechRecognition;
}

/**
 * 平台接口：Web 和 Mac 的差别只在这里。页面不判断 isNative()，只问能力（ARCHITECTURE.md 第 3、4 节）。
 *
 * F0 先落地能力表和界面偏好。投递 intake、随手记 notes（B1）、采集 capture（B1）、本机会话 sessions（B2）、
 * 窗口 window（F1 的 shell 通道）随各自的合同落地再加进来，类型从 contracts 的生成物引入，不在这里手写。
 */

/** 平台能力。名字与原生 bootstrap 返回的 capabilities 一致（CONTRACTS.md 第 3 节）。 */
export const CAPABILITIES = [
  'capture.audio',
  'capture.screen',
  'quickNote.panel',
  'intake.native',
  'sessions.local',
  'dictation',
  'window.multi',
] as const;
export type Capability = (typeof CAPABILITIES)[number];

export const isCapability = (value: unknown): value is Capability =>
  typeof value === 'string' && (CAPABILITIES as readonly string[]).includes(value);

/** 界面偏好（侧栏宽度、主题、是否用新界面）。Mac 存在本机，按账号隔开；Web 存在浏览器。不放令牌和内容。 */
export interface PreferenceStore {
  get<T>(key: string): Promise<T | undefined>;
  set(key: string, value: unknown): Promise<void>;
}

export interface Platform {
  kind: 'mac' | 'web';
  capabilities: ReadonlySet<Capability>;
  /** 原生桥版本；Web 没有。B0 之前的 Mac 包不返回，按 '1.0' 处理。 */
  bridgeVersion?: string;
  preferences: PreferenceStore;
}

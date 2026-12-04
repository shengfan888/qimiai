/**
 * 界面层面的两个偏好：用不用新界面、明暗。新旧界面的入口都会读，所以只依赖偏好存储，不依赖壳。
 * 过渡期（F0–F5）新旧界面并存；F2 之后默认用新界面，F6 删掉旧界面和这个开关（ARCHITECTURE.md 7.4）。
 */
import { preferences } from './platform/preferences';
import type { PreferenceStore } from './platform/types';

export type ShellChoice = 'atelier' | 'legacy';
export type ThemeChoice = 'system' | 'light' | 'dark';

const SHELL_KEY = 'fde.ui.shell';
const THEME_KEY = 'fde.ui.theme';
/** F0、F1 默认旧界面；F2 完成后改成 'atelier' */
const DEFAULT_SHELL: ShellChoice = 'legacy';

export async function readShellChoice(store: PreferenceStore = preferences): Promise<ShellChoice> {
  try {
    const value = await store.get<string>(SHELL_KEY);
    return value === 'atelier' || value === 'legacy' ? value : DEFAULT_SHELL;
  } catch {
    return DEFAULT_SHELL;
  }
}

/** 切换后重新载入：两套界面的样式不能同时存在，只能整页换。 */
export async function switchShell(choice: ShellChoice, store: PreferenceStore = preferences) {
  await store.set(SHELL_KEY, choice);
  window.location.reload();
}

export async function readTheme(store: PreferenceStore = preferences): Promise<ThemeChoice> {
  try {
    const value = await store.get<string>(THEME_KEY);
    return value === 'light' || value === 'dark' ? value : 'system';
  } catch {
    return 'system';
  }
}

/** 跟随系统时不写 data-theme（atelier.css 用 light-dark() 跟着系统走）。 */
export function applyTheme(choice: ThemeChoice) {
  const root = document.documentElement;
  // 换的那一帧把过渡时长清零（app.css 第 1 节），两帧后恢复：否则各控件颜色变得有快有慢
  root.dataset.themeSwitching = '';
  if (choice === 'system') root.removeAttribute('data-theme');
  else root.dataset.theme = choice;
  requestAnimationFrame(() => requestAnimationFrame(() => delete root.dataset.themeSwitching));
}

export async function saveTheme(choice: ThemeChoice, store: PreferenceStore = preferences) {
  applyTheme(choice);
  await store.set(THEME_KEY, choice);
}

import '../../ui/styles/index.css';
import { StrictMode, type ReactNode } from 'react';
import { createRoot } from 'react-dom/client';
import { installCompat } from '../../ui/src/compat';
import { applyTheme, readTheme } from './appearance';
import { PlatformProvider } from './platform/context';
import type { Platform } from './platform/types';
import { AppShell } from './shell/AppShell';

/**
 * 挂载新界面。Web 和 Mac 共用，差别只在 platform 和 wrap：
 * wrap 套上各端自己的登录与请求上下文（Web 是 Application，Mac 是 DesktopApplication）。
 * 这个模块会带上新界面的样式，所以入口只在"使用新界面"打开时才动态载入它。
 */
export async function mount(element: HTMLElement, platform: Platform, wrap: (app: ReactNode) => ReactNode) {
  const root = document.documentElement;
  root.dataset.dir = 'atelier';
  document.querySelector('meta[name="color-scheme"]')?.setAttribute('content', 'light dark');
  // data-platform 留到 F1：Mac 透明标题栏落地后才需要给红绿灯留位（app.css 第 1 节）
  installCompat();
  applyTheme(await readTheme(platform.preferences));
  createRoot(element).render(
    <StrictMode>
      {wrap(
        <PlatformProvider platform={platform}>
          <AppShell />
        </PlatformProvider>,
      )}
    </StrictMode>,
  );
}

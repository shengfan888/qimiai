// 旧界面（石墨 ＋ lively.css）。过渡期只修缺陷，F6 删除。样式引入顺序与原来的 main.tsx 相同。
import { createRoot } from 'react-dom/client';
import { DesktopApplication } from '../../../packages/workbench/src/runtime';
import type { DesktopBootstrap } from '../../../packages/workbench/src/native';
import '../../../packages/ui/styles/workbench.css';
import { DesktopWorkbench } from './Workbench';
import './desktop.css';
import { Boot } from './boot';
import { transport } from './transport';

export function start(element: HTMLElement, initial?: DesktopBootstrap) {
  createRoot(element).render(
    <Boot initial={initial}>
      {(bootstrap, error) => (
        <DesktopApplication bootstrap={bootstrap} transport={transport}>
          <DesktopWorkbench bootstrap={bootstrap} bootstrapError={error} />
        </DesktopApplication>
      )}
    </Boot>,
  );
}

// 新界面（工坊）：壳和功能都在 packages/app，这里只套上本机身份和原生请求通道。
import { mount } from '../../../packages/app/src/mount';
import { macPlatform } from '../../../packages/app/src/platform/mac';
import { DesktopApplication } from '../../../packages/workbench/src/runtime';
import type { DesktopBootstrap } from '../../../packages/workbench/src/native';
import { Boot } from './boot';
import { transport } from './transport';

export function start(element: HTMLElement, initial: DesktopBootstrap) {
  return mount(element, macPlatform(initial), (app) => (
    <Boot initial={initial}>
      {(bootstrap) => (
        <DesktopApplication bootstrap={bootstrap} transport={transport}>
          {app}
        </DesktopApplication>
      )}
    </Boot>
  ));
}

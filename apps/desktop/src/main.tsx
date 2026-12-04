import { readShellChoice } from '../../../packages/app/src/appearance';
import { bindNativeActor, workbenchNative, type DesktopBootstrap } from '../../../packages/workbench/src/native';

/** 第一次拿身份最多等这么久；再久就先用旧界面，它的启动页会显示"正在打开"并继续等。 */
const FIRST_BOOTSTRAP_MS = 3000;

/**
 * 先拿本机身份（偏好按账号存，读之前要先有身份），再按"使用新界面"只载入一套界面和它的样式。
 * 拿不到身份就用旧界面：它的启动页会说明原因并自动重试。
 */
async function start(element: HTMLElement) {
  let initial: DesktopBootstrap | undefined;
  try {
    initial = await Promise.race([
      workbenchNative<DesktopBootstrap>('bootstrap'),
      new Promise<undefined>((resolve) => setTimeout(resolve, FIRST_BOOTSTRAP_MS)),
    ]);
    if (initial) bindNativeActor(initial.actor.id);
  } catch {
    initial = undefined;
  }
  if (initial && (await readShellChoice()) === 'atelier') return (await import('./atelier')).start(element, initial);
  (await import('./legacy')).start(element, initial);
}

void start(document.getElementById('root')!);

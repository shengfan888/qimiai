import { useEffect, useState, type ReactNode } from 'react';
import { ErrorNotice, Loading } from '../../../packages/ui/src';
import { bindNativeActor, workbenchNative, type DesktopBootstrap } from '../../../packages/workbench/src/native';

/**
 * 本机身份：入口已经拿过一次（initial），这里接着刷新——每 30 秒、窗口回到前台、身份或权限变化时。
 * 新旧界面共用；逻辑原样搬自旧的 main.tsx。
 */
export function Boot({
  initial,
  children,
}: {
  initial?: DesktopBootstrap;
  children: (bootstrap: DesktopBootstrap, error: unknown) => ReactNode;
}) {
  const [bootstrap, setBootstrap] = useState<DesktopBootstrap | undefined>(initial);
  const [error, setError] = useState<unknown>();
  useEffect(() => {
    let alive = true, inFlight = false;
    const refresh = async () => {
      if (inFlight) return; inFlight = true;
      try {
        const value = await workbenchNative<DesktopBootstrap>('bootstrap');
        if (alive) { bindNativeActor(value.actor.id); setBootstrap(value); setError(undefined); }
      } catch (value) { if (alive) setError(value); }
      finally { inFlight = false; }
    };
    void refresh();
    const timer = window.setInterval(() => { if (document.visibilityState === 'visible') void refresh(); }, 30000);
    const identity = (event: Event) => {
      const actor = (event as CustomEvent<DesktopBootstrap['actor']>).detail;
      if (!actor || typeof actor.id !== 'string' || typeof actor.display_name !== 'string' || actor.kind !== 'internal' || typeof actor.is_admin !== 'boolean') return;
      setBootstrap(previous => previous && previous.actor.id === actor.id ? { ...previous, actor } : previous);
      window.dispatchEvent(new Event('fde-permissions-changed'));
    };
    window.addEventListener('fde-workbench-identity', identity);
    window.addEventListener('fde-workbench-changed', refresh); window.addEventListener('fde-permissions-changed', refresh); window.addEventListener('focus', refresh);
    return () => { alive = false; clearInterval(timer); window.removeEventListener('fde-workbench-identity', identity); window.removeEventListener('fde-workbench-changed', refresh); window.removeEventListener('fde-permissions-changed', refresh); window.removeEventListener('focus', refresh); };
  }, []);
  if (!bootstrap) return <main className="split-form"><div className="stack"><h1 className="page-title">正在打开本地工作台</h1>{error ? <ErrorNotice error={error} /> : <Loading />}</div></main>;
  return <>{children(bootstrap, error)}</>;
}

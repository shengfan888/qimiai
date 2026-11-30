import { useEffect, useState } from 'react';
import { createRoot } from 'react-dom/client';
import { DesktopApplication } from '../../../packages/workbench/src/runtime';
import { bindNativeActor, workbenchNative, type DesktopBootstrap } from '../../../packages/workbench/src/native';
import type { NativeTransport } from '../../../packages/workbench/src/api';
import { ErrorNotice, Loading } from '../../../packages/workbench/src/ui';
import '../../../packages/ui/styles/workbench.css';
import { DesktopWorkbench } from './Workbench';
import './desktop.css';
const transport: NativeTransport = request => workbenchNative('request', request);
function Boot() {
  const [bootstrap, setBootstrap] = useState<DesktopBootstrap>(), [error, setError] = useState<unknown>();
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
  return <DesktopApplication bootstrap={bootstrap} transport={transport}><DesktopWorkbench bootstrap={bootstrap} bootstrapError={error} /></DesktopApplication>;
}
createRoot(document.getElementById('root')!).render(<Boot />);

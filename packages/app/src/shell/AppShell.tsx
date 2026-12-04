import { useEffect, useMemo, useState } from 'react';
import { PanelLeft } from 'lucide-react';
import { Empty } from '../../../ui/src';
import { route, useRoute } from '../../../workbench/src/runtime';
import { features } from '../features';
import { usePlatform } from '../platform/context';
import { createRegistry, type NavEntry } from '../registry';
import { Page } from '../shared/Page';
import { AccountMenu } from './AccountMenu';

const NARROW = '(max-width: 860px)'; // 与 app.css 第 9 节一致：窄于此侧栏收起，打开时浮在内容上
const narrow = () => window.matchMedia(NARROW).matches;

const isCurrent = (entry: NavEntry, pathname: string) =>
  entry.path === '/' ? pathname === '/' : pathname === entry.path || pathname.startsWith(`${entry.path}/`);

/**
 * 新界面的窗口：标题栏 ＋ 侧栏 ＋ 内容面。路由、侧栏入口都从注册表来，壳不认识具体功能。
 * F0 是空壳：采集胶囊、⌘K、检查器、投递、会话目录在 F1 加。
 */
export function AppShell() {
  const platform = usePlatform();
  const registry = useMemo(() => createRegistry(features, platform.capabilities), [platform]);
  const url = useRoute();
  const matched = registry.match(url.pathname);
  const [sidebar, setSidebar] = useState(() => !narrow());
  const [error, setError] = useState<string>();

  useEffect(() => { if (narrow()) setSidebar(false); }, [url.pathname]);
  useEffect(() => {
    // 窗口拖窄时侧栏收起（否则会变成浮层盖住内容）；拖宽时展开
    const query = window.matchMedia(NARROW);
    const changed = (event: MediaQueryListEvent) => setSidebar(!event.matches);
    query.addEventListener('change', changed);
    return () => query.removeEventListener('change', changed);
  }, []);
  useEffect(() => {
    const keydown = (event: KeyboardEvent) => {
      if ((event.metaKey || event.ctrlKey) && !event.altKey && event.key === '\\') {
        event.preventDefault();
        setSidebar((open) => !open);
      }
    };
    window.addEventListener('keydown', keydown);
    return () => window.removeEventListener('keydown', keydown);
  }, []);

  const View = matched?.route.view;
  return (
    <div className="app" data-sidebar={sidebar ? 'open' : 'closed'}>
      <header className="titlebar">
        <div className="titlebar-start">
          <button
            className="btn btn-ghost btn-icon btn-sm"
            type="button"
            aria-label={sidebar ? '收起侧栏' : '展开侧栏'}
            aria-expanded={sidebar}
            data-tip={`${sidebar ? '收起' : '展开'}侧栏 ⌘\\`}
            onClick={() => setSidebar(!sidebar)}
          >
            <PanelLeft className="i" />
          </button>
        </div>
        <span aria-hidden="true" />
        <div className="titlebar-end">
          <AccountMenu onError={setError} />
        </div>
      </header>

      <aside className="sidebar" aria-label="侧栏">
        <nav className="nav" aria-label="主导航">
          {registry.nav.map((entry) => (
            <a
              key={entry.path}
              className="nav-item"
              href={route(entry.path)}
              aria-current={isCurrent(entry, url.pathname) ? 'page' : undefined}
            >
              <entry.icon className="i" />
              {entry.label}
            </a>
          ))}
        </nav>
        <div className="side-scroll">
          {registry.sidebar.map((section) => <section.view key={section.id} />)}
        </div>
        <div className="side-foot">
          {registry.foot.map((entry) => (
            <a
              key={entry.path}
              className="btn btn-ghost btn-icon btn-sm"
              href={route(entry.path)}
              aria-label={entry.label}
              aria-current={isCurrent(entry, url.pathname) ? 'page' : undefined}
              data-tip={entry.label}
            >
              <entry.icon className="i" />
            </a>
          ))}
        </div>
      </aside>

      <main className="sheet" id="main" tabIndex={-1} onPointerDown={() => { if (sidebar && narrow()) setSidebar(false); }}>
        {error && <p className="alert alert-danger" role="alert">{error}</p>}
        {matched && View ? (
          <View params={matched.params} query={url.searchParams} />
        ) : (
          <Page title="未找到这个页面">
            <Empty title="未找到这个页面" detail="从左侧的入口打开页面。" />
          </Page>
        )}
      </main>
    </div>
  );
}

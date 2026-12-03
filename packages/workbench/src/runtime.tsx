import {
  createContext,
  useContext,
  useEffect,
  useMemo,
  useRef,
  useState,
  useSyncExternalStore,
  type ReactNode,
} from "react";
import {
  QueryClient,
  QueryClientProvider,
  useInfiniteQuery,
  useQuery,
  useQueryClient,
} from "@tanstack/react-query";
import {
  ApiError,
  WorkbenchAPI,
  type Identity,
  type Page,
  type Row,
  type Surface,
  type NativeTransport,
} from "./api";
import { bindNativeActor, type DesktopBootstrap } from './native';

const Runtime = createContext<{
  api: WorkbenchAPI;
  actor: Identity;
  generation: number;
  surface: Surface;
  desktop?: boolean;
  cloudConnected?: boolean;
} | null>(null);
export function useRuntime() {
  const value = useContext(Runtime);
  if (!value) throw new Error("缺少登录上下文");
  return value;
}
export function route(path: string) {
  const management = window.location.hash.startsWith('#/management') || isManagementMirror();
  return "#" + (management && !path.startsWith('/management') ? '/management' : '') + path;
}
export function isManagementMirror() {
  const flagged = new URLSearchParams(window.location.search).get('desktop_management') === '1' || (window as Window & { __FDE_DESKTOP_MANAGEMENT__?: boolean }).__FDE_DESKTOP_MANAGEMENT__ === true;
  try { return flagged || sessionStorage.getItem('fde.desktopManagement') === '1'; } catch { return flagged; }
}
export function navigate(path: string) {
  window.location.hash = route(path);
}
const subscribe = (callback: () => void) => {
  window.addEventListener("hashchange", callback);
  return () => window.removeEventListener("hashchange", callback);
};
export function useRoute(raw = false) {
  const hash = useSyncExternalStore(
    subscribe,
    () => window.location.hash || "#/",
  );
  const path = hash.slice(1);
  return new URL(!raw && /^\/management(?:\/|\?|$)/.test(path) ? path.replace(/^\/management(?=\/|\?|$)/, '') || '/' : path, "https://local.invalid");
}

/** Bundled pages accept only the identity established by the native account boundary. */
export function DesktopApplication({ bootstrap, transport, children }: {
  bootstrap: DesktopBootstrap; transport: NativeTransport; children: ReactNode;
}) {
  const [client] = useState(() => new QueryClient({ defaultOptions: {
    queries: { retry: false, staleTime: 15000, refetchOnWindowFocus: true }, mutations: { retry: false },
  } }));
  const api = useMemo(() => new WorkbenchAPI('internal', transport, bootstrap.backendOrigin), [transport, bootstrap.backendOrigin]);
  const [generation, setGeneration] = useState(0);
  const previous = useRef(bootstrap.actor.id);
  if (previous.current !== bootstrap.actor.id) {
    api.reset(); client.clear(); previous.current = bootstrap.actor.id;
  }
  bindNativeActor(bootstrap.actor.id); api.bindActor(bootstrap.actor.id);
  useEffect(() => {
    const refresh = () => { if (document.visibilityState === 'visible') void client.invalidateQueries({ predicate: q => q.queryKey[0] === 'resource' }); };
    const changed = () => { api.reset(); api.bindActor(bootstrap.actor.id); client.clear(); setGeneration(value => value + 1); };
    window.addEventListener('fde-workbench-changed', refresh);
    window.addEventListener('fde-permissions-changed', changed);
    window.addEventListener('focus', refresh);
    const timer = window.setInterval(refresh, 30000);
    return () => { clearInterval(timer); window.removeEventListener('fde-workbench-changed', refresh); window.removeEventListener('fde-permissions-changed', changed); window.removeEventListener('focus', refresh); api.reset(); };
  }, [api, client, bootstrap.actor.id]);
  useEffect(() => { if (!bootstrap.cloudConnected) client.removeQueries({ predicate: q => q.queryKey[0] === 'resource' }); }, [bootstrap.cloudConnected, client]);
  return <QueryClientProvider client={client}><Runtime.Provider value={{ api, actor: bootstrap.actor, generation, surface: 'internal', desktop: true, cloudConnected: bootstrap.cloudConnected }}><div key={bootstrap.actor.id}>{children}</div></Runtime.Provider></QueryClientProvider>;
}

function Events({
  api,
  onChanged,
}: {
  api: WorkbenchAPI;
  onChanged: () => void;
}) {
  const client = useQueryClient();
  useEffect(() => {
    let source: EventSource | undefined,
      stopped = false,
      timer: ReturnType<typeof setTimeout> | undefined,
      cursor: string | undefined,
      attempt = 0;
    const invalidate = () =>
      void client.invalidateQueries({
        predicate: (q) => q.queryKey[0] === "resource",
      });
    const observe = (event: MessageEvent) => {
      if (event.lastEventId) cursor = event.lastEventId;
      invalidate();
    };
    const connect = async () => {
      try {
        if (!cursor) {
          const baseline = await api.read<{ cursor: number }>(
            api.path("/events/baseline"),
          );
          cursor = String(baseline.cursor);
          invalidate();
        }
        if (stopped) return;
        source = new EventSource(
          api.url(api.path("/events")) +
            "?cursor=" +
            encodeURIComponent(cursor),
          { withCredentials: true },
        );
        source.onopen = () => {
          attempt = 0;
          window.dispatchEvent(new CustomEvent("fde-online", { detail: true }));
        };
        source.onmessage = observe;
        source.addEventListener("cursor", (event) => {
          cursor = (event as MessageEvent).lastEventId || cursor;
          invalidate();
        });
        source.addEventListener("authorization_changed", () => {
          source?.close();
          onChanged();
        });
        // Every durable batch ends with a cursor event, including named domain events.
        source.onerror = () => {
          source?.close();
          cursor = undefined;
          window.dispatchEvent(
            new CustomEvent("fde-online", { detail: false }),
          );
          if (!stopped)
            timer = setTimeout(
              connect,
              Math.min(30000, 1000 * 2 ** Math.min(attempt++, 5)),
            );
        };
      } catch (error) {
        if (stopped) return;
        if (error instanceof ApiError && [401, 403].includes(error.status)) {
          onChanged();
          return;
        }
        timer = setTimeout(
          connect,
          Math.min(30000, 1000 * 2 ** Math.min(attempt++, 5)),
        );
      }
    };
    void connect();
    return () => {
      stopped = true;
      source?.close();
      if (timer) clearTimeout(timer);
    };
  }, [api, client, onChanged]);
  return null;
}

export function Application({
  surface,
  children,
}: {
  surface: Surface;
  children: ReactNode;
}) {
  const [client] = useState(
    () =>
      new QueryClient({
        defaultOptions: {
          queries: {
            retry: (count, error) =>
              count < 1 &&
              !(
                error instanceof ApiError &&
                error.status >= 400 &&
                error.status < 500
              ),
            staleTime: 15000,
            refetchOnWindowFocus: true,
          },
          mutations: { retry: false },
        },
      }),
  );
  const [api] = useState(() => new WorkbenchAPI(surface));
  return (
    <QueryClientProvider client={client}>
      <Authenticated api={api} surface={surface}>
        {children}
      </Authenticated>
    </QueryClientProvider>
  );
}
function Authenticated({
  api,
  surface,
  children,
}: {
  api: WorkbenchAPI;
  surface: Surface;
  children: ReactNode;
}) {
  const client = useQueryClient();
  const [generation, setGeneration] = useState(0);
  const me = useQuery({
    queryKey: ["identity", surface, generation],
    queryFn: ({ signal }) =>
      api.read<Identity>(`/v1/auth/me?surface=${surface}`, signal),
    retry: false,
  });
  const previousActor = useRef<string | undefined>(undefined);
  const identityFailed =
    me.error instanceof ApiError && [401, 403].includes(me.error.status);
  const identityChanged =
    !!me.data &&
    !!previousActor.current &&
    me.data.id !== previousActor.current;
  const changed = useMemo(
    () => () => {
      api.reset();
      client.clear();
      setGeneration((v) => v + 1);
    },
    [api, client],
  );
  useEffect(() => {
    const listener = () => changed();
    window.addEventListener("fde-logout", listener);
    window.addEventListener("fde-permissions-changed", listener);
    return () => {
      window.removeEventListener("fde-logout", listener);
      window.removeEventListener("fde-permissions-changed", listener);
    };
  }, [changed]);
  useEffect(() => {
    if (identityFailed) {
      previousActor.current = undefined;
      api.reset();
      client.removeQueries({ predicate: (q) => q.queryKey[0] === "resource" });
    }
  }, [identityFailed, api, client]);
  useEffect(() => {
    if (me.data && !identityFailed) {
      const changedActor =
        previousActor.current && previousActor.current !== me.data.id;
      previousActor.current = me.data.id;
      if (changedActor) changed();
    }
  }, [me.data?.id, identityFailed, changed]);
  if (me.isPending || identityChanged)
    return (
      <main className="split-form">
        <div className="stack" role="status">
          <h1 className="page-title">正在恢复会话</h1>
          <div className="skeleton skeleton-line" />
        </div>
      </main>
    );
  if (!me.data || identityFailed)
    return (
      <main className="split">
        <section className="split-form">
          <div className="stack">
            <span className="logo-mark">F</span>
            <h1 className="page-title">
              {surface === "portal" ? "项目协作" : "FDE 工作台"}
            </h1>
            <p className="text-2">
              {surface === "portal"
                ? "查看项目进度，确认需求与交付。"
                : "让需求、执行和交付始终有据可查。"}
            </p>
            {me.error instanceof ApiError && me.error.status !== 401 && (
              <p className="alert alert-danger" role="alert">
                {me.error.message}
              </p>
            )}
            <a
              className="btn btn-primary"
              href={api.url(`/v1/auth/login?surface=${surface}`)}
            >
              使用组织账号登录
            </a>
            <p className="hint">身份验证在组织登录页面完成。</p>
          </div>
        </section>
        <aside className="split-art">
          <div className="stack">
            <p className="text-3">从一条需求开始</p>
            <h2 className="page-title">共同推进，清楚交付。</h2>
            <div className="list">
              <p className="list-row">明确需求与确认版本</p>
              <p className="list-row">查看证据、任务和进度</p>
              <p className="list-row">依据固定版本完成验收</p>
            </div>
          </div>
        </aside>
      </main>
    );
  if ((surface === "portal") !== (me.data.kind === "customer"))
    return (
      <main className="empty">
        <h1 className="empty-title">当前身份与入口不匹配</h1>
        <p>请使用对应的内部工作台或客户门户。</p>
        <button
          className="btn"
          onClick={async () => {
            await api.write(`/v1/auth/logout?surface=${surface}`);
            changed();
          }}
        >
          退出当前账号
        </button>
      </main>
    );
  // Bind only the accepted identity, before children can start resource reads.
  // A changed cached identity is held behind the revalidation screen above.
  api.bindActor(me.data.id);
  return (
    <Runtime.Provider value={{ api, actor: me.data, generation, surface }}>
      <Events
        key={`events:${me.data.id}:${generation}`}
        api={api}
        onChanged={changed}
      />
      <div key={`workspace:${me.data.id}:${generation}`}>{children}</div>
    </Runtime.Provider>
  );
}
export function useResource<T = Row>(path: string | undefined) {
  const { api, actor, generation, surface, cloudConnected } = useRuntime();
  return useQuery({
    queryKey: ["resource", surface, actor.id, generation, path],
    queryFn: ({ signal }) => api.read<T>(path!, signal),
    enabled: !!path && cloudConnected !== false,
  });
}
export function useCollection<T = Row>(path: string | undefined) {
  const { api, actor, generation, surface, cloudConnected } = useRuntime();
  return useInfiniteQuery({
    queryKey: ["resource", surface, actor.id, generation, path, "pages"],
    initialPageParam: "",
    queryFn: ({ pageParam, signal }) =>
      api.read<Page<T>>(
        path! +
          (pageParam
            ? (path!.includes("?") ? "&" : "?") +
              "after=" +
              encodeURIComponent(pageParam)
            : ""),
        signal,
      ),
    getNextPageParam: (last) => last.next_cursor || undefined,
    enabled: !!path && cloudConnected !== false,
  });
}
export function useRefresh() {
  const c = useQueryClient();
  return () =>
    c.invalidateQueries({ predicate: (q) => q.queryKey[0] === "resource" });
}

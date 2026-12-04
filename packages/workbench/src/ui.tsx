import {
  useEffect,
  useId,
  useState,
  type FormEvent,
  type ReactNode,
} from "react";
import {
  Check,
  ChevronDown,
  LogOut,
  Menu,
  RefreshCw,
  Search,
} from "lucide-react";
import type { UseQueryResult } from "@tanstack/react-query";
import { ApiError, text, type Row, type WriteOptions } from "./api";
import {
  navigate,
  route,
  useCollection,
  useRefresh,
  useRuntime,
} from "./runtime";

// 展示组件已搬到 packages/ui/src（F0）。这里先重新导出，旧页面不用一起改；新代码直接从 packages/ui 引入。
import {
  labels, date, size, Status, Markdown, ErrorNotice, Empty, Loading, Dialog,
  Header as UIHeader, Table as UITable, type Column as UIColumn,
} from "../../ui/src";
export { labels, date, size, Status, Markdown, ErrorNotice, Empty, Loading, Dialog };
export type Column = UIColumn<Row>;
/** 旧签名：back 是路由路径，这里换成完整地址再交给 packages/ui 的页头。 */
export function Header({ back, ...props }: { title: string; description?: string; actions?: ReactNode; back?: string }) {
  return <UIHeader {...props} backHref={back ? route(back) : undefined} />;
}
export function Table(props: { items: Row[]; columns: Column[]; onOpen?: (row: Row) => void }) {
  return <UITable {...props} />;
}
export function QueryState<T>({
  query,
  children,
}: {
  query: UseQueryResult<T, Error>;
  children: (value: T) => ReactNode;
}) {
  if (query.isPending) return <Loading />;
  if (query.error)
    return (
      <ErrorNotice error={query.error} retry={() => void query.refetch()} />
    );
  return <>{query.data && children(query.data)}</>;
}
export type Navigation = { href: string; label: string; icon: ReactNode; secondary?: boolean };
export function Frame({
  children,
  navigation,
  title,
  toolbar,
  beforeLogout,
}: {
  children: ReactNode;
  navigation: Navigation[];
  title: string;
  toolbar?: ReactNode;
  beforeLogout?: () => boolean | Promise<boolean>;
}) {
  const { api, actor, surface } = useRuntime();
  const [open, setOpen] = useState(false);
  const [error, setError] = useState<unknown>();
  const [online, setOnline] = useState(true);
  useEffect(() => {
    const listener = (e: Event) =>
      setOnline((e as CustomEvent<boolean>).detail);
    window.addEventListener("fde-online", listener);
    return () => window.removeEventListener("fde-online", listener);
  }, []);
  const current = window.location.hash.slice(1).replace(/^\/management(?=\/|\?|$)/, '') || "/";
  return (
    <>
      <a
        className="skip-link"
        href="#main"
        onClick={(e) => {
          e.preventDefault();
          document.getElementById("main")?.focus();
        }}
      >
        跳到正文
      </a>
      <div className="shell" data-surface={surface}>
        <aside className="sidebar" data-open={open}>
          <a className="workspace" href={route("/")}>
            <span className="logo-mark">F</span>
            <strong>{surface === "portal" ? "项目协作" : "FDE 工作台"}</strong>
          </a>
          <nav className="nav" aria-label="主导航">
            {navigation.map((n) => (
              <a
                key={n.href}
                className={`nav-item${n.secondary ? ' nav-secondary' : ''}`}
                href={route(n.href)}
                onClick={() => setOpen(false)}
                aria-current={
                  (
                    n.href === "/"
                      ? current === "/"
                      : current.startsWith(n.href)
                  )
                    ? "page"
                    : undefined
                }
              >
                {n.icon}
                {n.label}
              </a>
            ))}
          </nav>
          <div className="workspace">
            <span className="avatar">
              {actor.display_name?.slice(0, 1) || "我"}
            </span>
            <div className="grow truncate">
              <strong>{actor.display_name}</strong>
              <p className="text-3">
                {surface === "portal" ? "客户协作空间" : "内部工作空间"}
              </p>
            </div>
            <button
              className="btn btn-ghost btn-icon"
              aria-label="退出登录"
              onClick={async () => {
                if (beforeLogout && !await beforeLogout()) return;
                try {
                  await api.write(`/v1/auth/logout?surface=${surface}`);
                  window.dispatchEvent(new Event("fde-logout"));
                } catch (e) {
                  setError(e);
                }
              }}
            >
              <LogOut className="i" />
            </button>
          </div>
        </aside>
        <main className="sheet" id="main" tabIndex={-1}>
          {toolbar}
          <div className="sheet-scroll">
            <div className="topbar">
              <button
                className="btn btn-ghost btn-icon"
                data-menu
                aria-label="切换导航"
                aria-expanded={open}
                onClick={() => setOpen(!open)}
              >
                <Menu className="i" />
              </button>
              <span className="text-2">{title}</span>
              <span className="grow" />
              <span className={`badge ${online ? "" : "badge-warn"}`}>
                {online ? "已连接" : "正在重连"}
              </span>
              <a
                className="btn btn-ghost btn-sm"
                href={route("/notifications")}
              >
                通知
              </a>
            </div>
            <div className="page">
              <ErrorNotice error={error} />
              {children}
            </div>
          </div>
        </main>
      </div>
    </>
  );
}
export type Field = {
  name: string;
  label: string;
  type?:
    | "text"
    | "textarea"
    | "email"
    | "url"
    | "number"
    | "date"
    | "datetime-local"
    | "select"
    | "multiselect"
    | "checkbox";
  required?: boolean;
  hint?: string;
  options?: { value: string; label: string }[];
  initial?: unknown;
  min?: number;
  max?: number;
  maxLength?: number;
};
export function Form({
  fields,
  label,
  onSave,
  onCancel,
  description,
}: {
  fields: Field[];
  label: string;
  onSave: (values: Record<string, unknown>) => Promise<unknown>;
  onCancel?: () => void;
  description?: string;
}) {
  const [values, setValues] = useState<Record<string, unknown>>(() =>
    Object.fromEntries(
      fields.map((f) => [
        f.name,
        f.initial ??
          (f.type === "multiselect" ? [] : f.type === "checkbox" ? false : ""),
      ]),
    ),
  );
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState<unknown>();
  const id = useId();
  const refresh = useRefresh();
  async function save(e: FormEvent) {
    e.preventDefault();
    if (busy) return;
    setBusy(true);
    setError(undefined);
    try {
      const body = { ...values };
      for (const f of fields) {
        if (f.type === "number" && body[f.name] !== "")
          body[f.name] = Number(body[f.name]);
        if (f.type === "datetime-local" && body[f.name])
          body[f.name] = new Date(String(body[f.name])).toISOString();
      }
      await onSave(body);
      await refresh();
    } catch (e) {
      setError(e);
    } finally {
      setBusy(false);
    }
  }
  return (
    <form
      onSubmit={save}
      className="stack"
      onKeyDown={(e) => {
        if (
          e.key === "Enter" &&
          (e.nativeEvent.isComposing || e.keyCode === 229)
        )
          e.preventDefault();
      }}
    >
      {description && <p className="text-2">{description}</p>}
      <ErrorNotice error={error} />
      <div className="form-fields">
        {fields.map((f) => (
          <div className="field" key={f.name}>
            <label className="label" htmlFor={`${id}-${f.name}`}>
              {f.label}
              {f.required && <span aria-hidden="true"> *</span>}
            </label>
            {f.type === "textarea" ? (
              <textarea
                className="textarea"
                id={`${id}-${f.name}`}
                value={String(values[f.name] ?? "")}
                onChange={(e) =>
                  setValues({ ...values, [f.name]: e.target.value })
                }
                required={f.required}
                maxLength={f.maxLength ?? 50000}
                rows={5}
              />
            ) : f.type === "select" || f.type === "multiselect" ? (
              <select
                className="select"
                id={`${id}-${f.name}`}
                multiple={f.type === "multiselect"}
                value={
                  f.type === "multiselect"
                    ? (values[f.name] as string[])
                    : String(values[f.name] ?? "")
                }
                onChange={(e) =>
                  setValues({
                    ...values,
                    [f.name]:
                      f.type === "multiselect"
                        ? Array.from(e.target.selectedOptions, (o) => o.value)
                        : e.target.value,
                  })
                }
                required={f.required}
              >
                {f.type === "select" && <option value="">请选择</option>}
                {f.options?.map((o) => (
                  <option key={o.value} value={o.value}>
                    {o.label}
                  </option>
                ))}
              </select>
            ) : f.type === "checkbox" ? (
              <input
                id={`${id}-${f.name}`}
                className="check"
                type="checkbox"
                checked={!!values[f.name]}
                onChange={(e) =>
                  setValues({ ...values, [f.name]: e.target.checked })
                }
              />
            ) : (
              <input
                className="input"
                id={`${id}-${f.name}`}
                type={f.type || "text"}
                value={String(values[f.name] ?? "")}
                onChange={(e) =>
                  setValues({ ...values, [f.name]: e.target.value })
                }
                required={f.required}
                min={f.min}
                max={f.max}
                maxLength={f.maxLength ?? 200}
              />
            )}{" "}
            {f.hint && <p className="hint">{f.hint}</p>}
            {error instanceof ApiError &&
              error.fields
                ?.filter((v) => v.location.includes(f.name))
                .map((v, i) => (
                  <p className="field-error" key={i}>
                    {f.label}不符合要求（{v.code}）
                  </p>
                ))}
          </div>
        ))}
      </div>
      <div className="row">
        <button className="btn btn-primary" type="submit" disabled={busy}>
          {busy ? "正在保存…" : label}
        </button>
        {onCancel && (
          <button
            className="btn"
            type="button"
            disabled={busy}
            onClick={onCancel}
          >
            取消
          </button>
        )}
      </div>
    </form>
  );
}
export function MutationButton({
  label,
  path,
  body,
  options,
  confirm,
  onDone,
  primary = false,
  disabled = false,
}: {
  label: string;
  path: string;
  body?: unknown;
  options?: WriteOptions;
  confirm?: string;
  onDone?: (value: Row) => void;
  primary?: boolean;
  disabled?: boolean;
}) {
  const { api } = useRuntime();
  const refresh = useRefresh();
  const [busy, setBusy] = useState(false),
    [error, setError] = useState<unknown>(),
    [open, setOpen] = useState(false);
  async function run() {
    if (busy) return;
    setBusy(true);
    setError(undefined);
    try {
      const result = await api.write<Row>(path, body, options);
      await refresh();
      setOpen(false);
      onDone?.(result);
    } catch (e) {
      setError(e);
    } finally {
      setBusy(false);
    }
  }
  return (
    <>
      <button
        className={`btn ${primary ? "btn-primary" : ""}`}
        disabled={disabled || busy}
        onClick={() => (confirm ? setOpen(true) : void run())}
      >
        {busy ? "处理中…" : label}
      </button>
      {!open && error && <ErrorNotice error={error} />}{" "}
      {open && (
        <Dialog
          title={label}
          onClose={() => {
            if (!busy) setOpen(false);
          }}
        >
          <p>{confirm}</p>
          <ErrorNotice error={error} />
          <div className="dialog-foot">
            <button
              className="btn"
              disabled={busy}
              onClick={() => setOpen(false)}
            >
              取消
            </button>
            <button
              className="btn btn-primary"
              disabled={busy}
              onClick={() => void run()}
            >
              {busy ? "处理中…" : label}
            </button>
          </div>
        </Dialog>
      )}
    </>
  );
}
export function Collection({
  path,
  columns,
  onOpen,
  filterPlaceholder = "筛选已加载内容",
  children,
}: {
  path: string;
  columns: Column[];
  onOpen?: (r: Row) => void;
  filterPlaceholder?: string;
  children?: (items: Row[]) => ReactNode;
}) {
  const q = useCollection(path);
  const [filter, setFilter] = useState("");
  const items = q.data?.pages.flatMap((p) => p.items) || [];
  const visible = filter
    ? items.filter((r) =>
        ["title", "name", "filename", "path", "body"].some((k) =>
          text(r, k).toLowerCase().includes(filter.toLowerCase()),
        ),
      )
    : items;
  return (
    <div className="stack">
      <div className="toolbar">
        <label className="input">
          <Search className="i" />
          <input
            aria-label={filterPlaceholder}
            placeholder={filterPlaceholder}
            value={filter}
            onChange={(e) => setFilter(e.target.value)}
          />
        </label>
        <span className="grow" />
        <button className="btn btn-ghost" onClick={() => void q.refetch()}>
          <RefreshCw className="i" />
          刷新
        </button>
      </div>
      {q.isPending ? (
        <Loading />
      ) : q.error ? (
        <ErrorNotice error={q.error} retry={() => void q.refetch()} />
      ) : children ? (
        children(visible)
      ) : (
        <Table items={visible} columns={columns} onOpen={onOpen} />
      )}
      <div className="row">
        <span className="text-3">已加载 {items.length} 项</span>
        <span className="grow" />
        {q.hasNextPage && (
          <button
            className="btn"
            disabled={q.isFetchingNextPage}
            onClick={() => void q.fetchNextPage()}
          >
            {q.isFetchingNextPage ? "加载中…" : "加载更多"}
            <ChevronDown className="i" />
          </button>
        )}
      </div>
    </div>
  );
}
export function Fields({
  row,
  fields,
}: {
  row: Record<string, unknown>;
  fields: [string, string][];
}) {
  return (
    <dl className="dl">
      {fields.map(([key, label]) => (
        <div key={key}>
          <dt>{label}</dt>
          <dd>
            {typeof row[key] === "boolean"
              ? row[key]
                ? "是"
                : "否"
              : typeof row[key] === "string" || typeof row[key] === "number"
                ? String(row[key])
                : "—"}
          </dd>
        </div>
      ))}
    </dl>
  );
}
export function SelectFrom({
  path,
  onSelect,
  label = "选择",
  multiple = false,
}: {
  path: string;
  onSelect: (items: Row[]) => void;
  label?: string;
  multiple?: boolean;
}) {
  const q = useCollection(path);
  const [selected, setSelected] = useState<Set<string>>(new Set());
  const items = q.data?.pages.flatMap((p) => p.items) || [];
  return (
    <div className="stack">
      {q.isPending ? <Loading /> : <ErrorNotice error={q.error} />}
      <div className="list">
        {items.map((r) => (
          <label className="list-row" key={r.id}>
            <input
              className="check"
              type={multiple ? "checkbox" : "radio"}
              name="selection"
              checked={selected.has(r.id)}
              onChange={() =>
                setSelected((s) => {
                  const n = multiple ? new Set(s) : new Set<string>();
                  n.has(r.id) ? n.delete(r.id) : n.add(r.id);
                  return n;
                })
              }
            />
            <span className="grow">
              {text(
                r,
                "display_name",
                text(r, "title", text(r, "name", text(r, "path", r.id))),
              )}
            </span>
            <Status value={r.state || r.status || r.role} />
          </label>
        ))}
      </div>
      {q.hasNextPage && (
        <button className="btn" onClick={() => void q.fetchNextPage()}>
          加载更多
        </button>
      )}
      <button
        className="btn btn-primary"
        disabled={!selected.size}
        onClick={() => onSelect(items.filter((r) => selected.has(r.id)))}
      >
        <Check className="i" />
        {label}
      </button>
    </div>
  );
}

import {
  useEffect,
  useId,
  useRef,
  useState,
  type FormEvent,
  type ReactNode,
} from "react";
import {
  ArrowLeft,
  ArrowRight,
  Check,
  ChevronDown,
  FileText,
  LogOut,
  Menu,
  Plus,
  RefreshCw,
  Search,
  X,
} from "lucide-react";
import ReactMarkdown from "react-markdown";
import remarkGfm from "remark-gfm";
import type { UseQueryResult } from "@tanstack/react-query";
import { ApiError, text, type Row, type WriteOptions } from "./api";
import {
  navigate,
  route,
  useCollection,
  useRefresh,
  useRuntime,
} from "./runtime";

export const labels: Record<string, string> = {
  active: "进行中",
  paused: "已暂停",
  completed: "已完成",
  archived: "已归档",
  planned: "计划中",
  in_progress: "进行中",
  pending: "待开始",
  blocked: "有阻碍",
  in_review: "待复核",
  cancelled: "已取消",
  draft: "草稿",
  clarification: "澄清中",
  pending_confirmation: "待确认",
  confirmed: "已确认",
  superseded: "已有新版本",
  frozen: "已冻结",
  published: "已发布",
  accepted: "已验收",
  rejected: "已退回",
  open: "待处理",
  fulfilled: "已补齐",
  ready: "就绪",
  queued: "排队中",
  leased: "处理中",
  succeeded: "已完成",
  dead: "需处理",
  failed: "失败",
  unknown: "待对账",
  review_required: "待人工审阅",
  starting: "启动中",
  working: "执行中",
  waiting_for_person: "等待人工处理",
  round_complete: "本轮结束",
  ended: "已结束",
  pending_start: "待启动",
  internal: "内部",
  customer: "客户",
  private: "私有",
  owner: "负责人",
  editor: "协作者",
  viewer: "只读成员",
  customer_submitter: "客户提交人",
  customer_confirmer: "客户确认人",
  relevant: "相关",
  cross_project: "跨项目",
  uncertain: "待判断",
  excluded: "已排除",
  disabled: "未启用",
  not_configured: "未配置",
  opted_out: "未订阅",
};
export function Status({ value }: { value: unknown }) {
  const v = typeof value === "string" ? value : "";
  return (
    <span
      className={`badge ${["completed", "confirmed", "accepted", "succeeded", "ready"].includes(v) ? "badge-ok" : ["blocked", "failed", "rejected", "dead"].includes(v) ? "badge-danger" : ["pending_confirmation", "waiting_for_person", "review_required", "unknown"].includes(v) ? "badge-warn" : ""}`}
    >
      {labels[v] || v || "—"}
    </span>
  );
}
export function date(value: unknown) {
  if (typeof value !== "string") return "—";
  const d = new Date(value);
  return Number.isNaN(d.getTime())
    ? value
    : new Intl.DateTimeFormat("zh-CN", {
        dateStyle: "medium",
        timeStyle: "short",
      }).format(d);
}
export function size(value: unknown) {
  if (typeof value !== "number") return "—";
  if (value < 1024) return `${value} B`;
  if (value < 1024 ** 2) return `${(value / 1024).toFixed(1)} KB`;
  return `${(value / 1024 ** 2).toFixed(1)} MB`;
}
export function Markdown({ children }: { children: string }) {
  return (
    <div className="prose">
      <ReactMarkdown
        remarkPlugins={[remarkGfm]}
        skipHtml
        components={{
          a: ({ href, children }) => (
            <a href={href} target="_blank" rel="noopener noreferrer">
              {children}
            </a>
          ),
          img: ({ alt }) => (
            <span className="text-2">[图片：{alt || "未加载外部资源"}]</span>
          ),
        }}
      >
        {children}
      </ReactMarkdown>
    </div>
  );
}
export function ErrorNotice({
  error,
  retry,
}: {
  error: unknown;
  retry?: () => void;
}) {
  if (!error) return null;
  const e = error as Error;
  return (
    <div className="alert alert-danger" role="alert">
      <div className="stack">
        <strong>
          {error instanceof ApiError && error.status === 409
            ? "内容已变化，请先刷新核对"
            : error instanceof ApiError && error.status === 410
              ? "内容或访问基线已失效"
              : "暂时无法完成"}
        </strong>
        <span>{e.message || "请重试。"}</span>
        {error instanceof ApiError && error.correlation && (
          <small className="mono">排查编号 {error.correlation}</small>
        )}
        {retry && (
          <button className="btn btn-sm" onClick={retry}>
            <RefreshCw className="i" />
            重新获取
          </button>
        )}
      </div>
    </div>
  );
}
export function Empty({
  title = "这里还没有内容",
  detail = "新增内容后会显示在这里。",
  action,
}: {
  title?: string;
  detail?: string;
  action?: ReactNode;
}) {
  return (
    <div className="empty">
      <FileText className="i text-3" />
      <h2 className="empty-title">{title}</h2>
      <p className="empty-desc">{detail}</p>
      {action && <div className="empty-actions">{action}</div>}
    </div>
  );
}
export function Loading() {
  return (
    <div className="stack" role="status" aria-label="正在加载">
      <div className="skeleton skeleton-line" />
      <div className="skeleton skeleton-line" />
      <div className="skeleton skeleton-line" />
    </div>
  );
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
export function Header({
  title,
  description,
  actions,
  back,
}: {
  title: string;
  description?: string;
  actions?: ReactNode;
  back?: string;
}) {
  return (
    <header className="page-head">
      <div>
        {back && (
          <a className="btn btn-ghost btn-sm" href={route(back)}>
            <ArrowLeft className="i" />
            返回
          </a>
        )}
        <h1 className="page-title">{title}</h1>
        {description && <p className="page-desc">{description}</p>}
      </div>
      <div className="row">{actions}</div>
    </header>
  );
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
export function Dialog({
  title,
  children,
  onClose,
  wide = false,
}: {
  title: string;
  children: ReactNode;
  onClose: () => void;
  wide?: boolean;
}) {
  const ref = useRef<HTMLDialogElement>(null);
  const id = useId();
  useEffect(() => {
    ref.current?.showModal();
    return () => ref.current?.close();
  }, []);
  return (
    <dialog
      className="dialog"
      data-wide={wide}
      ref={ref}
      aria-labelledby={id}
      onCancel={(event) => { event.preventDefault(); onClose(); }}
    >
      <div className="dialog-head row">
        <h2 className="dialog-title grow" id={id}>
          {title}
        </h2>
        <button
          className="btn btn-ghost btn-icon"
          onClick={onClose}
          aria-label="关闭"
        >
          <X className="i" />
        </button>
      </div>
      <div className="dialog-body">{children}</div>
      <div className="dialog-foot" />
    </dialog>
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
export type Column = {
  label: string;
  render: (row: Row) => ReactNode;
  numeric?: boolean;
};
export function Table({
  items,
  columns,
  onOpen,
}: {
  items: Row[];
  columns: Column[];
  onOpen?: (row: Row) => void;
}) {
  if (!items.length) return <Empty />;
  return (
    <div className="table-wrap">
      <div className="table-scroll">
        <table className="table">
          <thead>
            <tr>
              {columns.map((c) => (
                <th key={c.label} className={c.numeric ? "num" : undefined}>
                  {c.label}
                </th>
              ))}
              {onOpen && (
                <th>
                  <span className="sr-only">详情</span>
                </th>
              )}
            </tr>
          </thead>
          <tbody>
            {items.map((row, i) => (
              <tr key={row.id || i}>
                {columns.map((c) => (
                  <td key={c.label} className={c.numeric ? "num" : undefined}>
                    {c.render(row)}
                  </td>
                ))}
                {onOpen && (
                  <td>
                    <button
                      className="btn btn-ghost btn-sm"
                      onClick={() => onOpen(row)}
                      aria-label={`查看${text(row, "title", text(row, "name", "详情"))}`}
                    >
                      查看
                      <ArrowRight className="i" />
                    </button>
                  </td>
                )}
              </tr>
            ))}
          </tbody>
        </table>
      </div>
    </div>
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

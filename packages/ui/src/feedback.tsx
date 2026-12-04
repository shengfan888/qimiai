import type { ReactNode } from "react";
import { FileText, RefreshCw } from "lucide-react";

/** 请求错误里界面会用到的字段（workbench 的 ApiError 带这些）；这里按形状读，不引用 workbench。 */
type Described = { status?: unknown; correlation?: unknown; message?: unknown };

export function ErrorNotice({
  error,
  retry,
}: {
  error: unknown;
  retry?: () => void;
}) {
  if (!error) return null;
  const e = (typeof error === "object" ? error : {}) as Described;
  const status = typeof e.status === "number" ? e.status : undefined;
  const correlation = typeof e.correlation === "string" ? e.correlation : undefined;
  const message = typeof e.message === "string" ? e.message : "";
  return (
    <div className="alert alert-danger" role="alert">
      <div className="stack">
        <strong>
          {status === 409
            ? "内容已变化，请先刷新核对"
            : status === 410
              ? "内容或访问基线已失效"
              : "暂时无法完成"}
        </strong>
        <span>{message || "请重试。"}</span>
        {correlation && <small className="mono">排查编号 {correlation}</small>}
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

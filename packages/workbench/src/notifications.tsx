import { useState } from "react";
import { Check, ExternalLink } from "lucide-react";
import { object, text, type Row } from "./api";
import { navigate, useResource, useRuntime } from "./runtime";
import {
  Collection,
  ErrorNotice,
  Header,
  MutationButton,
  QueryState,
  Status,
  date,
} from "./ui";

export function notificationDestination(row: Row) {
  const p = text(row, "project_id");
  const target = object(row.target);
  const id = text(target, "id");
  const kind = text(target, "type");
  const base = `/projects/${p}`;
  if (kind === "requirement") return `${base}/requirements/${id}`;
  if (kind === "release") return `${base}/releases/${id}`;
  if (kind === "submission") return `${base}/submissions/${id}`;
  if (kind === "message") return `${base}/conversations`;
  if (kind === "material_request") return `${base}/materials`;
  return base;
}
export function Notifications({
  onResolve,
}: {
  onResolve?: (row: Row) => React.ReactNode;
}) {
  const { api } = useRuntime();
  const [unread, setUnread] = useState(false);
  const [error, setError] = useState<unknown>();
  async function openNotice(row: Row) {
    setError(undefined);
    try {
      const target = object(row.target);
      if (target.type === "message") {
        const m = await api.read<Row>(api.path(`/messages/${target.id}`));
        navigate(
          `/projects/${m.project_id}/conversations/${m.conversation_id}?message=${m.id}`,
        );
      } else navigate(notificationDestination(row));
    } catch (e) {
      setError(e);
    }
  }
  const summary = useResource<Row>(api.path("/notifications/summary"));
  return (
    <>
      <Header
        title="通知与待办"
        description="已读与已处理分别记录，确认之后仍可查看原对象。"
      />
      <ErrorNotice error={error} />
      <QueryState query={summary}>
        {(value) => (
          <div className="stats">
            <div className="stat">
              <p className="stat-label">未读通知</p>
              <strong className="stat-value num">
                {String(value.unread_count ?? 0)}
              </strong>
            </div>
            <div className="stat">
              <p className="stat-label">待处理事项</p>
              <strong className="stat-value num">
                {String(value.open_todo_count ?? 0)}
              </strong>
            </div>
          </div>
        )}
      </QueryState>
      <label className="row">
        <input
          className="check"
          type="checkbox"
          checked={unread}
          onChange={(e) => setUnread(e.target.checked)}
        />
        仅看未读
      </label>
      <Collection
        path={api.path("/notifications") + (unread ? "?unread_only=true" : "")}
        columns={[]}
      >
        {(items) => (
          <div className="list">
            {items.map((row) => (
              <article
                className="list-row"
                data-unread={!row.read_at}
                key={row.id}
              >
                <div className="grow">
                  <p className="list-title">
                    {text(row, "text", "有新的项目动态")}
                  </p>
                  <p className="list-desc">
                    {date(row.occurred_at)} {row.read_at ? "· 已读" : "· 未读"}
                  </p>
                </div>
                <div className="row">
                  <button
                    className="btn btn-sm"
                    onClick={() => void openNotice(row)}
                  >
                    <ExternalLink className="i" />
                    查看
                  </button>
                  {!row.read_at && (
                    <MutationButton
                      label="标为已读"
                      path={api.path(`/notifications/${row.id}/read`)}
                      options={{ revision: row.revision }}
                    />
                  )}
                  {onResolve?.(row)}
                </div>
              </article>
            ))}
          </div>
        )}
      </Collection>
    </>
  );
}

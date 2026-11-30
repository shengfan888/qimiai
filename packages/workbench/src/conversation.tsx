import { randomUUID } from './uuid';
import { useEffect, useState, type ReactNode } from "react";
import { ApiError, object, rows, text, type Row } from "./api";
import {
  attemptKey,
  clearAttempts,
  readAttempt,
  removeAttempt,
  saveAttempt,
  type MessageAttempt,
} from "./message-attempt";
import {
  navigate,
  route,
  useCollection,
  useRefresh,
  useResource,
  useRoute,
  useRuntime,
} from "./runtime";
import {
  Dialog,
  Empty,
  ErrorNotice,
  Form,
  Header,
  Markdown,
  MutationButton,
  QueryState,
  SelectFrom,
  date,
} from "./ui";
import { Attachments, FixedFiles } from "./files";

export type ReferenceSource = { kind: string; label: string; path: string };
function draftKey(actor: string, surface: string, id: string) {
  return `fde:draft:v1:${surface}:${actor}:${id}`;
}
function readDraft(key: string) {
  try {
    const saved = JSON.parse(sessionStorage.getItem(key) || "null");
    return saved &&
      Date.now() - saved.at < 86400000 &&
      typeof saved.body === "string"
      ? saved.body.slice(0, 20000)
      : "";
  } catch {
    return "";
  }
}
function clearAccountDrafts(actor: string, surface: string) {
  clearAttempts(actor, surface);
  const prefix = `fde:draft:v1:${surface}:${actor}:`;
  try {
    for (const key of Object.keys(sessionStorage))
      if (key.startsWith(prefix)) sessionStorage.removeItem(key);
  } catch {
    /* unavailable storage never prevents sending */
  }
}
export function ReferenceCards({
  references,
  projectID,
}: {
  references: unknown;
  projectID: string;
}) {
  return (
    <div className="stack">
      {rows(references).map((r, i) => {
        if (r.restricted)
          return (
            <div className="alert" key={i}>
              这个引用当前无权查看
            </div>
          );
        const kind = text(r, "kind"),
          id = text(r, "object_id");
        if (["asset_version", "media"].includes(kind))
          return <FixedFiles key={`${id}-${i}`} ids={[id]} anchor={r} />;
        const tab = (
          {
            requirement_version: "requirements",
            task: "tasks",
            release: "releases",
            execution: "executions",
          } as Record<string, string>
        )[kind];
        return tab ? (
          <a
            key={`${id}-${i}`}
            className="btn btn-ghost"
            href={route(
              `/projects/${projectID}/${tab}${kind === "execution" ? `?run=${id}` : `/${id}`}`,
            )}
          >
            {
              (
                {
                  requirement_version: "需求版本",
                  task: "任务",
                  release: "固定交付",
                  execution: "执行记录",
                } as Record<string, string>
              )[kind]
            }{" "}
            · {id.slice(-8)}
          </a>
        ) : null;
      })}
    </div>
  );
}
function PublishedFiles({
  projectID,
  onSelect,
}: {
  projectID: string;
  onSelect: (files: Row[]) => void;
}) {
  const { api } = useRuntime();
  const q = useCollection(api.path(`/projects/${projectID}/releases`));
  const [selected, setSelected] = useState<Set<string>>(new Set());
  const files = new Map<string, Row>();
  for (const release of q.data?.pages.flatMap((p) => p.items) || [])
    for (const f of rows(object(release.manifest).files))
      if (
        ["published", "accepted", "rejected"].includes(text(release, "state"))
      )
        files.set(f.id, f);
  return (
    <div className="stack">
      <p className="hint">
        仅可引用所有参与人有权查看的已发布文件。不同客户的交付受众仍由服务端核验。
      </p>
      <ErrorNotice error={q.error} />
      <div className="list">
        {[...files.values()].map((f) => (
          <label className="list-row" key={f.id}>
            <input
              className="check"
              type="checkbox"
              checked={selected.has(f.id)}
              onChange={() =>
                setSelected((old) => {
                  const n = new Set(old);
                  n.has(f.id) ? n.delete(f.id) : n.add(f.id);
                  return n;
                })
              }
            />
            <span>{text(f, "filename")}</span>
          </label>
        ))}
      </div>
      {!q.isPending && !files.size && (
        <Empty
          title="还没有可引用的已发布文件"
          detail="先提交新材料，由负责人整理并发布交付。"
        />
      )}
      {q.hasNextPage && (
        <button className="btn" onClick={() => void q.fetchNextPage()}>
          加载更多交付
        </button>
      )}
      <button
        className="btn btn-primary"
        disabled={!selected.size}
        onClick={() =>
          onSelect([...files.values()].filter((f) => selected.has(f.id)))
        }
      >
        引用固定文件
      </button>
    </div>
  );
}
function AnchorForm({
  file,
  onSave,
}: {
  file: Row;
  onSave: (reference: Record<string, unknown>) => void;
}) {
  const current = object(file.reference);
  return (
    <Form
      description="页码、单元格或时间片段绑定当前固定版本。媒体片段同时填写起止毫秒；采集轨道标识仅在已有原始记录时填写。"
      fields={[
        {
          name: "page",
          label: "PDF 页码",
          type: "number",
          min: 1,
          initial: current.page,
        },
        {
          name: "cell",
          label: "表格单元格",
          maxLength: 40,
          initial: current.cell,
        },
        {
          name: "start_ms",
          label: "片段起点（毫秒）",
          type: "number",
          min: 0,
          initial: current.start_ms,
        },
        {
          name: "end_ms",
          label: "片段终点（毫秒）",
          type: "number",
          min: 0,
          initial: current.end_ms,
        },
        {
          name: "transcript_version_id",
          label: "固定转写版本（可选）",
          initial: current.transcript_version_id,
        },
        {
          name: "session_id",
          label: "采集会话标识（可选）",
          initial: current.session_id,
        },
        {
          name: "track_id",
          label: "采集轨道标识（可选）",
          initial: current.track_id,
        },
      ]}
      label="保存引用位置"
      onSave={async (b) => {
        const values = Object.fromEntries(
          Object.entries(b).filter(([, v]) => v !== "" && v !== undefined),
        );
        const media = "start_ms" in values || "end_ms" in values;
        if (
          media &&
          (typeof values.start_ms !== "number" ||
            typeof values.end_ms !== "number" ||
            values.end_ms <= values.start_ms)
        )
          throw new Error("媒体片段必须有有效起止毫秒，终点大于起点。");
        if (
          !media &&
          ["transcript_version_id", "session_id", "track_id"].some(
            (k) => k in values,
          )
        )
          throw new Error("转写或采集标识必须对应明确的媒体片段。");
        if (Boolean(values.session_id) !== Boolean(values.track_id))
          throw new Error("采集会话和轨道标识需要成对提供。");
        onSave({ kind: media ? "media" : "asset_version", ...values });
      }}
    />
  );
}
export function ConversationThread({
  id,
  projectID,
  sources,
  controls,
}: {
  id: string;
  projectID: string;
  sources: ReferenceSource[];
  controls?: (conversation: Row) => ReactNode;
}) {
  const { api, actor, surface } = useRuntime();
  const refresh = useRefresh();
  const url = useRoute();
  const detail = useResource<Row>(api.path(`/conversations/${id}`));
  const messages = useCollection(api.path(`/conversations/${id}/messages`));
  const entries = messages.data?.pages.flatMap((p) => p.items) || [];
  const focusID = url.searchParams.get("message");
  const focused = useResource<Row>(
    focusID ? api.path(`/messages/${focusID}`) : undefined,
  );
  const key = draftKey(actor.id, surface, id);
  const pendingKey = attemptKey(actor.id, surface, id);
  const [pending, setPending] = useState<MessageAttempt | undefined>(() =>
    readAttempt(pendingKey),
  );
  const [body, setBody] = useState(
    () => pending?.payload.body ?? readDraft(key),
  );
  const [restored] = useState(() => !!readDraft(key));
  const [files, setFiles] = useState<Row[]>([]),
    [refs, setRefs] = useState<Row[]>([]),
    [source, setSource] = useState<ReferenceSource>();
  const [published, setPublished] = useState(false),
    [anchor, setAnchor] = useState<Row>(),
    [edit, setEdit] = useState<Row>();
  const [busy, setBusy] = useState(false),
    [error, setError] = useState<unknown>();
  useEffect(() => {
    try {
      if (body)
        sessionStorage.setItem(key, JSON.stringify({ body, at: Date.now() }));
      else sessionStorage.removeItem(key);
    } catch {
      /* Private input may remain in memory if storage is unavailable. */
    }
  }, [key, body]);
  useEffect(() => {
    const clear = () => clearAccountDrafts(actor.id, surface);
    window.addEventListener("fde-logout", clear);
    return () => window.removeEventListener("fde-logout", clear);
  }, [actor.id, surface]);
  async function send() {
    if (busy || (!pending && !body.trim() && !files.length && !refs.length))
      return;
    setBusy(true);
    setError(undefined);
    const attempt = pending || {
      key: randomUUID(),
      payload: {
        body,
        references: [
          ...files.map((v) => ({
            kind: "asset_version",
            object_id: v.id,
            ...object(v.reference),
          })),
          ...refs.map(({ kind, object_id }) => ({ kind, object_id })),
        ],
        client_message_id: randomUUID(),
      },
    };
    // Persist the immutable operation before the first network effect. A remount
    // or reload must never turn an uncertain send into a new business message.
    saveAttempt(pendingKey, attempt);
    setPending(attempt);
    try {
      await api.write(
        api.path(`/conversations/${id}/messages`),
        attempt.payload,
        { key: attempt.key },
      );
      removeAttempt(pendingKey);
      setPending(undefined);
      setBody("");
      setFiles([]);
      setRefs([]);
      await refresh();
    } catch (e) {
      if (e instanceof ApiError && e.code === "idempotency_policy_changed") {
        // The server rejected this cached HTTP response under a changed policy.
        // A new transport key re-enters authorization; the durable message ID
        // and exact payload still guarantee a single business message.
        const recheck = { ...attempt, key: randomUUID() };
        saveAttempt(pendingKey, recheck);
        setPending(recheck);
      } else if (e instanceof ApiError && [400, 422].includes(e.status)) {
        removeAttempt(pendingKey);
        setPending(undefined);
      }
      setError(e);
    } finally {
      setBusy(false);
    }
  }
  function renderMessage(message: Row, unread = false) {
    return (
      <article
        className="list-row"
        data-message
        key={message.id}
        id={`message-${message.id}`}
      >
        <div className="row">
          <strong>
            {message.author_id === actor.id
              ? "我"
              : `成员 · ${text(message, "author_id").slice(-6)}`}
          </strong>
          <time className="text-3">{date(message.created_at)}</time>
          {unread && <span className="badge">未读</span>}
          {Boolean(message.edited_at) && (
            <small className="text-3">已编辑</small>
          )}
          <span className="grow" />
          {!message.deleted && message.author_id === actor.id && (
            <>
              <button
                className="btn btn-ghost btn-sm"
                disabled={rows(message.references).some((r) => r.restricted)}
                onClick={() => setEdit(message)}
              >
                编辑
              </button>
              <MutationButton
                label="删除"
                path={api.path(`/messages/${message.id}`)}
                options={{ method: "DELETE", revision: message.revision }}
                confirm="删除消息正文与引用，保留删除占位和审计记录。"
              />
            </>
          )}
        </div>
        {message.deleted ? (
          <p className="text-3">消息已删除</p>
        ) : (
          <>
            <Markdown>{text(message, "body")}</Markdown>
            <ReferenceCards
              references={message.references}
              projectID={projectID}
            />
          </>
        )}
      </article>
    );
  }
  return (
    <QueryState query={detail}>
      {(conversation) => {
        const membership = object(conversation.membership),
          lastRead = text(membership, "last_read_id");
        const customerConversation = text(conversation, "kind").startsWith(
          "customer_",
        );
        return (
          <div className="stack" data-conversation>
            <Header
              title={text(conversation, "title")}
              back={`/projects/${projectID}/conversations`}
              description={`可见历史从 ${date(membership.history_since)} 开始。`}
              actions={controls?.(conversation)}
            />
            {surface === "portal" && (
              <MutationButton
                label="退出讨论"
                path={api.path(`/conversations/${id}/leave`)}
                options={{ revision: conversation.revision }}
                confirm="退出后将无法继续读取此讨论。重新加入需由负责人安排。"
                onDone={() => navigate(`/projects/${projectID}/conversations`)}
              />
            )}
            {focusID && (
              <section className="stack">
                <h3>通知定位的消息</h3>
                <QueryState query={focused}>
                  {(m) =>
                    m.conversation_id === id ? (
                      renderMessage(m)
                    ) : (
                      <Empty title="消息不属于此讨论" />
                    )
                  }
                </QueryState>
              </section>
            )}
            <ErrorNotice
              error={messages.error}
              retry={() => void messages.refetch()}
            />
            <div className="list" aria-live="polite">
              {!entries.length && !messages.isPending && (
                <Empty
                  title="开始这段讨论"
                  detail="发送文字或引用固定文件与已发布对象。"
                />
              )}
              {entries.map((m) =>
                renderMessage(m, !lastRead || m.id > lastRead),
              )}
            </div>
            {messages.hasNextPage && (
              <button
                className="btn"
                disabled={messages.isFetchingNextPage}
                onClick={() => void messages.fetchNextPage()}
              >
                加载后续消息
              </button>
            )}
            {entries.length > 0 &&
              (!lastRead || entries.at(-1)!.id > lastRead) && (
                <MutationButton
                  label="标记已读至此处"
                  path={api.path(`/conversations/${id}/read`)}
                  body={{ message_id: entries.at(-1)!.id }}
                  options={{
                    revision:
                      typeof membership.revision === "number"
                        ? membership.revision
                        : undefined,
                  }}
                />
              )}
            <section className="stack" data-compose>
              <h3>回复讨论</h3>
              {restored && !pending && (
                <p className="hint">
                  未发送文字已在本标签页恢复。权限变化后，附件和对象引用需要重新选择。
                </p>
              )}
              {pending && (
                <p className="alert alert-warn" role="status">
                  这条消息的发送结果尚未确认。核验时会保留原文、
                  {pending.payload.references.length}{" "}
                  项引用和同一次发送标识，确认后才可继续编辑。
                </p>
              )}
              <ErrorNotice error={error} />
              <textarea
                className="textarea"
                aria-label="消息内容"
                placeholder="写下进展、疑问，或引用一份固定版本资料…"
                rows={4}
                maxLength={20000}
                value={body}
                disabled={busy || !!pending}
                onChange={(e) => setBody(e.target.value)}
                onKeyDown={(e) => {
                  if (
                    (e.metaKey || e.ctrlKey) &&
                    e.key === "Enter" &&
                    !e.nativeEvent.isComposing
                  ) {
                    e.preventDefault();
                    void send();
                  }
                }}
              />
              <fieldset
                className="stack"
                disabled={busy || !!pending}
                style={{ border: 0, padding: 0, margin: 0, minWidth: 0 }}
              >
                {customerConversation ? (
                  <div className="row">
                    <button
                      className="btn btn-sm"
                      onClick={() => setPublished(true)}
                    >
                      引用已发布文件
                    </button>
                    <a
                      className="btn btn-ghost btn-sm"
                      href={route(`/projects/${projectID}/submissions`)}
                    >
                      提交新材料
                    </a>
                  </div>
                ) : (
                  <Attachments
                    projectID={projectID}
                    value={files}
                    onChange={setFiles}
                  />
                )}
                {files.map((f) => (
                  <div className="row" key={f.id}>
                    <span className="grow">
                      {text(f, "filename", f.id)}{" "}
                      {Object.keys(object(f.reference)).length > 0 && (
                        <span className="badge">含定位</span>
                      )}
                    </span>
                    <button className="btn btn-sm" onClick={() => setAnchor(f)}>
                      设置引用位置
                    </button>
                    {customerConversation && (
                      <button
                        className="btn btn-ghost btn-sm"
                        onClick={() =>
                          setFiles(files.filter((v) => v.id !== f.id))
                        }
                      >
                        移除
                      </button>
                    )}
                  </div>
                ))}
                <div className="row">
                  {sources
                    .filter(
                      (s) =>
                        !customerConversation ||
                        !["task", "execution"].includes(s.kind),
                    )
                    .map((s) => (
                      <button
                        className="btn btn-sm"
                        disabled={busy}
                        key={s.kind}
                        onClick={() => setSource(s)}
                      >
                        引用{s.label}
                      </button>
                    ))}
                </div>
                {refs.map((ref, i) => (
                  <div className="row" key={i}>
                    <span className="grow">{text(ref, "title")}</span>
                    <button
                      className="btn btn-ghost btn-sm"
                      onClick={() => setRefs(refs.filter((_, n) => n !== i))}
                    >
                      移除引用
                    </button>
                  </div>
                ))}
              </fieldset>
              <div className="row">
                <button
                  className="btn btn-primary"
                  disabled={
                    busy ||
                    (!pending &&
                      !body.trim() &&
                      !files.length &&
                      !refs.length) ||
                    files.length + refs.length > 20
                  }
                  onClick={() => void send()}
                >
                  {busy
                    ? "正在发送…"
                    : pending
                      ? "核验并继续原发送"
                      : "发送消息"}
                </button>
                <span className="hint">
                  ⌘ / Ctrl + Enter 发送 · 引用最多 20 项
                </span>
              </div>
            </section>
            {source && (
              <Dialog
                title={`引用${source.label}`}
                onClose={() => setSource(undefined)}
              >
                <SelectFrom
                  path={source.path}
                  multiple
                  onSelect={(selected) => {
                    setRefs([
                      ...refs,
                      ...selected
                        .filter(
                          (v) =>
                            !refs.some(
                              (r) =>
                                r.object_id === v.id && r.kind === source.kind,
                            ),
                        )
                        .map((v) => ({
                          id: v.id,
                          kind: source.kind,
                          object_id: v.id,
                          title: text(v, "title", text(v, "branch", v.id)),
                        })),
                    ]);
                    setSource(undefined);
                  }}
                />
              </Dialog>
            )}
            {published && (
              <Dialog
                title="引用已发布的固定文件"
                onClose={() => setPublished(false)}
              >
                <PublishedFiles
                  projectID={projectID}
                  onSelect={(chosen) => {
                    setFiles([
                      ...files,
                      ...chosen.filter(
                        (v) => !files.some((f) => f.id === v.id),
                      ),
                    ]);
                    setPublished(false);
                  }}
                />
              </Dialog>
            )}
            {anchor && (
              <Dialog title="固定证据定位" onClose={() => setAnchor(undefined)}>
                <AnchorForm
                  file={anchor}
                  onSave={(reference) => {
                    setFiles(
                      files.map((f) =>
                        f.id === anchor.id ? { ...f, reference } : f,
                      ),
                    );
                    setAnchor(undefined);
                  }}
                />
              </Dialog>
            )}
            {edit && (
              <Dialog title="编辑消息" onClose={() => setEdit(undefined)}>
                <Form
                  fields={[
                    {
                      name: "body",
                      label: "消息内容",
                      type: "textarea",
                      initial: edit.body,
                      maxLength: 20000,
                    },
                  ]}
                  label="保存修改"
                  onSave={async (b) => {
                    await api.write(
                      api.path(`/messages/${edit.id}`),
                      { ...b, references: edit.references },
                      { method: "PATCH", revision: edit.revision },
                    );
                    setEdit(undefined);
                  }}
                />
              </Dialog>
            )}
          </div>
        );
      }}
    </QueryState>
  );
}

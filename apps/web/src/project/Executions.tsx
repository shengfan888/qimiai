import { useEffect, useState } from "react";
import { object, text, type Row } from "../../../../packages/workbench/src/api";
import {
  useCollection,
  useResource,
  useRuntime,
  useRoute,
  route,
} from "../../../../packages/workbench/src/runtime";
import {
  Collection,
  Dialog,
  ErrorNotice,
  Form,
  Header,
  QueryState,
  Status,
  date,
} from "../../../../packages/workbench/src/ui";

type NativeWindow = Window & {
  webkit?: {
    messageHandlers?: {
      executionIntent?: {
        postMessage: (v: { run_id: string; action: "start" | "open" }) => void;
      };
    };
  };
};
function nativeBridge() {
  return (window as NativeWindow).webkit?.messageHandlers?.executionIntent;
}
export function Executions({
  project,
  canEdit,
  canManage,
}: {
  project: Row;
  canEdit: boolean;
  canManage: boolean;
}) {
  const { api } = useRuntime();
  const url = useRoute();
  const linked = useResource<Row>(
    url.searchParams.get("run")
      ? `/v1/executions/${url.searchParams.get("run")}`
      : undefined,
  );
  const [mode, setMode] = useState<"binding" | "start" | Row>();
  const [selected, setSelected] = useState<Row>();
  const [error, setError] = useState<unknown>();
  const tasks = useCollection(
    canEdit ? `/v1/projects/${project.id}/tasks` : undefined,
  );
  const bindings = useCollection(
    `/v1/projects/${project.id}/bindings?active=true`,
  );
  const devices = useCollection(canEdit ? "/v1/devices" : undefined);
  const taskOptions =
    tasks.data?.pages
      .flatMap((p) => p.items)
      .map((r) => ({ value: r.id, label: text(r, "title") })) || [];
  function openNative(run: Row) {
    try {
      if (!nativeBridge())
        throw new Error(
          "请在 Mac 工作台中打开此项目，由原生窗口确认并启动终端。",
        );
      nativeBridge()!.postMessage({
        run_id: run.id,
        action: run.state === "pending_start" ? "start" : "open",
      });
    } catch (e) {
      setError(e);
    }
  }
  return (
    <>
      <Header
        title="执行工作区"
        description="终端在本机运行。网页只提交执行意图，设备、目录与简报由 Mac 原生窗口确认。"
        actions={
          <>
            {canManage && (
              <button className="btn" onClick={() => setMode("binding")}>
                绑定工作区
              </button>
            )}
            {canEdit && (
              <button
                className="btn btn-primary"
                onClick={() => setMode("start")}
              >
                新建执行
              </button>
            )}
          </>
        }
      />
      <ErrorNotice error={error} />
      {url.searchParams.has("run") && (
        <QueryState query={linked}>
          {(r) => (
            <div className="alert">
              <span className="grow">
                定位执行：{text(r, "branch")} · {text(r, "state")}
              </span>
              <button className="btn" onClick={() => setSelected(r)}>
                查看该次执行
              </button>
            </div>
          )}
        </QueryState>
      )}
      {!nativeBridge() && (
        <div className="alert">
          当前为浏览器模式，可以查看与准备执行；交互终端请使用 Mac 工作台。
        </div>
      )}
      <Collection
        path={`/v1/executions?project_id=${project.id}`}
        columns={[
          {
            label: "任务与分支",
            render: (r) => (
              <div>
                <a href={route(`/projects/${project.id}/tasks/${r.task_id}`)}>
                  查看任务
                </a>
                <p className="mono cell-sub">{text(r, "branch")}</p>
              </div>
            ),
          },
          {
            label: "执行器",
            render: (r) => `${text(r, "provider")} / ${text(r, "agent")}`,
          },
          { label: "状态", render: (r) => <Status value={r.state} /> },
          { label: "最近观测", render: (r) => date(r.last_observed_at) },
          {
            label: "终端",
            render: (r) => (
              <button className="btn btn-sm" onClick={() => openNative(r)}>
                {r.state === "pending_start"
                  ? "原生确认并启动"
                  : "打开本机终端"}
              </button>
            ),
          },
        ]}
        onOpen={setSelected}
      />
      <details>
        <summary>工作区绑定</summary>
        <Collection
          path={`/v1/projects/${project.id}/bindings`}
          columns={[
            {
              label: "工作区",
              render: (r) => (
                <div>
                  {text(r, "computer")} / {text(r, "workspace")}
                  <p className="cell-sub">{text(r, "repository_remote")}</p>
                </div>
              ),
            },
            { label: "提供方", render: (r) => text(r, "provider") },
            {
              label: "隔离方式",
              render: (r) => (r.terminal_isolation ? "独立终端" : "独立工作区"),
            },
          ]}
        />
      </details>
      <h3>待认领代码提交</h3>
      <Collection
        path={`/v1/code-links?project_id=${project.id}`}
        columns={[
          { label: "分支", render: (r) => text(r, "branch") },
          {
            label: "提交",
            render: (r) => <code>{text(r, "commit_sha")}</code>,
          },
          {
            label: "状态",
            render: (r) =>
              r.task_id ? (
                <a href={route(`/projects/${project.id}/tasks/${r.task_id}`)}>
                  已关联任务
                </a>
              ) : (
                <Status value={r.state} />
              ),
          },
          {
            label: "操作",
            render: (r) =>
              canEdit && !r.task_id ? (
                <button className="btn btn-sm" onClick={() => setMode(r)}>
                  认领到任务
                </button>
              ) : null,
          },
        ]}
      />
      {mode && (
        <Dialog
          title={
            mode === "binding"
              ? "绑定本地或 Vibe42 工作区"
              : mode === "start"
                ? "准备新执行"
                : "认领代码提交"
          }
          wide
          onClose={() => setMode(undefined)}
        >
          {mode === "binding" ? (
            <Form
              fields={[
                {
                  name: "provider",
                  label: "执行提供方",
                  type: "select",
                  required: true,
                  initial: "local_pty",
                  options: [
                    { value: "local_pty", label: "本机终端" },
                    { value: "vibe42", label: "Vibe42" },
                  ],
                },
                { name: "computer", label: "设备标识", required: true },
                {
                  name: "workspace",
                  label: "工作区 / 本地绝对路径",
                  required: true,
                },
                {
                  name: "repository_remote",
                  label: "Git 远端地址",
                  required: true,
                  maxLength: 500,
                },
                { name: "repository_id", label: "仓库标识", required: true },
                {
                  name: "profile",
                  label: "CLI Profile",
                  initial: "default",
                  required: true,
                },
                {
                  name: "team",
                  label: "Vibe42 Team UUID",
                  initial: "local",
                  required: true,
                },
                {
                  name: "terminal_isolation",
                  label: "提供方支持独立终端",
                  type: "checkbox",
                  hint: "仅在已核验对应 CLI 能力后选择。",
                },
              ]}
              label="建立绑定"
              onSave={async (b) => {
                await api.write("/v1/bindings", {
                  ...b,
                  project_id: project.id,
                });
                setMode(undefined);
              }}
            />
          ) : (
            <>
              <Form
                fields={
                  mode === "start"
                    ? [
                        {
                          name: "task_id",
                          label: "任务",
                          type: "select",
                          required: true,
                          initial: url.searchParams.get("task"),
                          options: taskOptions,
                        },
                        {
                          name: "binding_id",
                          label: "工作区绑定",
                          type: "select",
                          required: true,
                          options:
                            bindings.data?.pages
                              .flatMap((p) => p.items)
                              .map((r) => ({
                                value: r.id,
                                label: `${text(r, "computer")} / ${text(r, "workspace")}`,
                              })) || [],
                        },
                        {
                          name: "device_id",
                          label: "运行设备",
                          type: "select",
                          required: true,
                          options:
                            devices.data?.pages
                              .flatMap((p) => p.items)
                              .filter((r) => !r.revoked)
                              .map((r) => ({
                                value: r.id,
                                label: text(r, "name"),
                              })) || [],
                        },
                        {
                          name: "agent",
                          label: "执行器",
                          type: "select",
                          required: true,
                          initial: "shell",
                          options: [
                            { value: "shell", label: "本机 Shell" },
                            { value: "codex", label: "Codex" },
                            { value: "claude", label: "Claude" },
                          ],
                        },
                      ]
                    : [
                        {
                          name: "task_id",
                          label: "关联任务",
                          type: "select",
                          required: true,
                          options: taskOptions,
                        },
                      ]
                }
                label={mode === "start" ? "创建执行申请" : "确认认领"}
                onSave={async (b) => {
                  const r = await api.write(
                    mode === "start"
                      ? "/v1/executions"
                      : `/v1/code-links/${mode.id}/claim`,
                    b,
                    {
                      revision:
                        typeof mode === "object" ? mode.revision : undefined,
                    },
                  );
                  setMode(undefined);
                  if (mode === "start") {
                    setSelected(r);
                    if (nativeBridge()) openNative(r);
                  }
                }}
              />
              {tasks.hasNextPage && (
                <button
                  className="btn"
                  onClick={() => void tasks.fetchNextPage()}
                >
                  加载更多任务
                </button>
              )}
              {bindings.hasNextPage && (
                <button
                  className="btn"
                  onClick={() => void bindings.fetchNextPage()}
                >
                  加载更多绑定
                </button>
              )}
              <p className="hint">
                找不到设备时，先在账号设置注册，再通过 Mac
                原生窗口导入设备凭据。
              </p>
            </>
          )}
        </Dialog>
      )}
      {selected && (
        <Dialog title="执行元数据" onClose={() => setSelected(undefined)}>
          <dl className="dl">
            {[
              "id",
              "state",
              "provider",
              "agent",
              "branch",
              "terminal_id",
              "generation",
            ].map((k) => (
              <div key={k}>
                <dt>
                  {
                    (
                      {
                        id: "执行编号",
                        state: "状态",
                        provider: "提供方",
                        agent: "执行器",
                        branch: "分支",
                        terminal_id: "终端标识",
                        generation: "运行代次",
                      } as Record<string, string>
                    )[k]
                  }
                </dt>
                <dd>{String(selected[k] ?? "—")}</dd>
              </div>
            ))}
          </dl>
          <button
            className="btn btn-primary"
            onClick={() => openNative(selected)}
          >
            在 Mac 原生窗口继续
          </button>
        </Dialog>
      )}
    </>
  );
}

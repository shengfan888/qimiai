import { useState } from "react";
import {
  object,
  rows,
  text,
  type Row,
} from "../../../../packages/workbench/src/api";
import {
  useCollection,
  useResource,
  useRuntime,
  route,
} from "../../../../packages/workbench/src/runtime";
import {
  Collection,
  Dialog,
  Form,
  Header,
  Markdown,
  MutationButton,
  QueryState,
  Status,
  Table,
  date,
} from "../../../../packages/workbench/src/ui";
import {
  Attachments,
  EvidenceLinks,
  FixedFiles,
} from "../../../../packages/workbench/src/files";
import { ModelFields } from "./Assets";

export function Intelligence({
  project,
  canEdit,
  canManage,
}: {
  project: Row;
  canEdit: boolean;
  canManage: boolean;
}) {
  const { api } = useRuntime();
  const [open, setOpen] = useState(false),
    [files, setFiles] = useState<Row[]>([]);
  const [selected, setSelected] = useState<string>();
  return (
    <>
      <Header
        title="AI 审阅"
        description="AI 只生成候选，负责人审核后才写入需求草稿和任务。"
        actions={
          canEdit && (
            <button className="btn btn-primary" onClick={() => setOpen(true)}>
              从资料提取需求候选
            </button>
          )
        }
      />
      <Collection
        path={`/v1/agent-runs?project_id=${project.id}`}
        columns={[
          {
            label: "模型",
            render: (r) => (
              <div>
                {text(r, "provider")} · {text(r, "model")}
                <p className="cell-sub">{text(r, "plugin_version")}</p>
              </div>
            ),
          },
          { label: "状态", render: (r) => <Status value={r.state} /> },
          { label: "创建时间", render: (r) => date(r.created_at) },
        ]}
        onOpen={(r) => setSelected(r.id)}
      />
      {open && (
        <Dialog title="提取需求候选" wide onClose={() => setOpen(false)}>
          <div className="stack">
            <Attachments
              projectID={project.id}
              value={files}
              onChange={setFiles}
            />
            {files.length > 0 && (
              <ModelFields
                projectID={project.id}
                onSubmit={async (b) => {
                  if (files.length > 10)
                    throw new Error("一次最多处理 10 份固定文件。");
                  const r = await api.write("/v1/agent-runs", {
                    ...b,
                    project_id: project.id,
                    version_ids: files.map((f) => f.id),
                  });
                  setOpen(false);
                  setFiles([]);
                  setSelected(r.id);
                }}
              />
            )}
            {!files.length && <p className="hint">先选择至少一份项目资料。</p>}
          </div>
        </Dialog>
      )}
      {selected && (
        <Dialog
          title="候选结果审阅"
          wide
          onClose={() => setSelected(undefined)}
        >
          <RunDetails
            id={selected}
            projectID={project.id}
            canEdit={canEdit}
            canManage={canManage}
            onSelect={setSelected}
          />
        </Dialog>
      )}
    </>
  );
}
function RunDetails({
  id,
  projectID,
  canEdit,
  canManage,
  onSelect,
}: {
  id: string;
  projectID: string;
  canEdit: boolean;
  canManage: boolean;
  onSelect: (id: string) => void;
}) {
  const { api, actor } = useRuntime();
  const q = useResource<Row>(`/v1/agent-runs/${id}`);
  const all = useCollection(`/v1/agent-runs?project_id=${projectID}`);
  const [mode, setMode] = useState<"rerun" | "compare" | number>();
  const [other, setOther] = useState("");
  const comparison = useResource<Row>(
    other ? `/v1/agent-runs/${id}/comparison?other_run_id=${other}` : undefined,
  );
  const [confirmed, setConfirmed] = useState<Row>();
  return (
    <QueryState query={q}>
      {(run) => (
        <div className="stack">
          <div className="row">
            <Status value={run.state} />
            <span>
              {text(run, "provider")} · {text(run, "model")}
            </span>
            <span className="grow" />
            {canEdit && (
              <button className="btn" onClick={() => setMode("rerun")}>
                重跑并保留旧结果
              </button>
            )}
            <button className="btn" onClick={() => setMode("compare")}>
              比较另一次结果
            </button>
            {run.owner_id === actor.id &&
              !["confirmed", "cancelled", "failed"].includes(
                text(run, "state"),
              ) && (
                <MutationButton
                  label="取消运行"
                  path={`/v1/agent-runs/${id}/cancel`}
                  options={{ revision: run.revision }}
                  confirm="停止尚未结束的处理，已确认的业务记录不会被撤销。"
                />
              )}
          </div>
          <FixedFiles ids={run.version_ids} />
          {Boolean(object(run.job).error_code) && (
            <div className="alert alert-warn">
              处理未完成：{text(object(run.job), "error_code")}
            </div>
          )}
          {rows(run.candidates).map((candidate, i) => (
            <section className="card stack" key={i}>
              <h3>{text(candidate, "title", `候选 ${i + 1}`)}</h3>
              <Markdown>{text(candidate, "description")}</Markdown>
              <EvidenceLinks value={candidate.evidence} />
              {canManage &&
                ["review_required", "confirmed"].includes(
                  text(run, "state"),
                ) && (
                  <button className="btn" onClick={() => setMode(i)}>
                    审核并写入需求与任务
                  </button>
                )}
            </section>
          ))}
          {confirmed && (
            <div className="alert alert-ok">
              已写入。
              <a
                href={route(
                  `/projects/${projectID}/requirements/${confirmed.requirement_version_id}`,
                )}
              >
                查看需求草稿
              </a>{" "}
              ·{" "}
              <a
                href={route(
                  `/projects/${projectID}/tasks/${confirmed.task_id}`,
                )}
              >
                查看任务
              </a>
            </div>
          )}
          {mode !== undefined && (
            <Dialog
              title={
                mode === "rerun"
                  ? "重跑需求提取"
                  : mode === "compare"
                    ? "比较固定输入的两次结果"
                    : "审核候选内容"
              }
              wide
              onClose={() => {
                setMode(undefined);
                setOther("");
              }}
            >
              {mode === "rerun" ? (
                <ModelFields
                  projectID={projectID}
                  onSubmit={async (b) => {
                    const r = await api.write(`/v1/agent-runs/${id}/rerun`, b);
                    setMode(undefined);
                    onSelect(r.id);
                  }}
                />
              ) : mode === "compare" ? (
                <div className="stack">
                  <label className="field">
                    <span className="label">比较对象</span>
                    <select
                      className="select"
                      value={other}
                      onChange={(e) => setOther(e.target.value)}
                    >
                      <option value="">选择另一次运行</option>
                      {all.data?.pages
                        .flatMap((p) => p.items)
                        .filter((r) => r.id !== id)
                        .map((r) => (
                          <option value={r.id} key={r.id}>
                            {date(r.created_at)} · {text(r, "model")}
                          </option>
                        ))}
                    </select>
                  </label>
                  {all.hasNextPage && (
                    <button
                      className="btn"
                      onClick={() => void all.fetchNextPage()}
                    >
                      加载更多运行
                    </button>
                  )}
                  {other && (
                    <QueryState query={comparison}>
                      {(result) => (
                        <>
                          <p>
                            {result.same_processed_input
                              ? "采用相同处理输入"
                              : "处理输入已有变化"}{" "}
                            ·{" "}
                            {result.same_candidates
                              ? "候选一致"
                              : "候选存在差异"}
                          </p>
                          <div className="grid">
                            {["left", "right"].map((side) => (
                              <div className="stack" key={side}>
                                {rows(object(result[side]).candidates).map(
                                  (c, i) => (
                                    <section key={i}>
                                      <h3>{text(c, "title")}</h3>
                                      <Markdown>
                                        {text(c, "description")}
                                      </Markdown>
                                      <EvidenceLinks value={c.evidence} />
                                    </section>
                                  ),
                                )}
                              </div>
                            ))}
                          </div>
                        </>
                      )}
                    </QueryState>
                  )}
                </div>
              ) : (
                <Form
                  fields={[
                    {
                      name: "title",
                      label: "需求和任务标题",
                      required: true,
                      initial: rows(run.candidates)[mode]?.title,
                    },
                    {
                      name: "description",
                      label: "审核后的描述",
                      type: "textarea",
                      initial: rows(run.candidates)[mode]?.description,
                      maxLength: 10000,
                    },
                  ]}
                  label="确认并创建业务记录"
                  description="再次确认同一候选会返回已有记录。"
                  onSave={async (b) => {
                    setConfirmed(
                      await api.write(
                        `/v1/agent-runs/${id}/confirm`,
                        { ...b, candidate_index: mode },
                        { revision: run.revision },
                      ),
                    );
                    setMode(undefined);
                  }}
                />
              )}
            </Dialog>
          )}
        </div>
      )}
    </QueryState>
  );
}

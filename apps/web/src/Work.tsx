import { AcceptanceDetails } from "../../../packages/workbench/src/acceptance";
import { useState } from "react";
import { Plus } from "lucide-react";
import {
  object,
  rows,
  text,
  type Row,
} from "../../../packages/workbench/src/api";
import {
  navigate,
  route,
  useCollection,
  useResource,
  useRuntime,
} from "../../../packages/workbench/src/runtime";
import {
  Collection,
  Dialog,
  Empty,
  Fields,
  Form,
  Header,
  Markdown,
  MutationButton,
  QueryState,
  Status,
  Table,
  date,
  labels,
  type Field,
} from "../../../packages/workbench/src/ui";
import {
  Attachments,
  EvidenceLinks,
  FixedFiles,
} from "../../../packages/workbench/src/files";

type ProjectProps = {
  project: Row;
  itemID?: string;
  canEdit: boolean;
  canManage?: boolean;
};
const choice = (values: string[]) =>
  values.map((v) => ({ value: v, label: labels[v] || v }));
const taskStates = (state: string) => [
  state,
  ...((
    {
      pending: ["in_progress", "cancelled"],
      in_progress: ["blocked", "in_review", "cancelled"],
      blocked: ["in_progress", "cancelled"],
      in_review: ["in_progress", "completed", "cancelled"],
    } as Record<string, string[]>
  )[state] || []),
];
const titleFields = (row?: Row): Field[] => [
  { name: "title", label: "标题", required: true, initial: row?.title },
  {
    name: "description",
    label: "详细说明",
    type: "textarea",
    required: true,
    initial: row?.description,
  },
];
function NewButton({ onClick, label }: { onClick: () => void; label: string }) {
  return (
    <button className="btn btn-primary" onClick={onClick}>
      <Plus className="i" />
      {label}
    </button>
  );
}

export function Requirements({
  project,
  itemID,
  canEdit,
  canManage,
}: ProjectProps) {
  const q = useResource<Row>(itemID ? `/v1/requirements/${itemID}` : undefined);
  const [create, setCreate] = useState(false);
  return (
    <>
      <Header
        title={itemID ? "需求详情" : "需求"}
        description="每次修改保留独立版本；团队确认后才可发布给客户。"
        back={itemID ? `/projects/${project.id}/requirements` : undefined}
        actions={
          !itemID &&
          canEdit && (
            <NewButton label="新建需求" onClick={() => setCreate(true)} />
          )
        }
      />
      {itemID ? (
        <QueryState query={q}>
          {(r) => (
            <RequirementDetail
              row={r}
              canEdit={canEdit}
              canManage={!!canManage}
            />
          )}
        </QueryState>
      ) : (
        <Collection
          path={`/v1/projects/${project.id}/requirements`}
          columns={[
            {
              label: "需求",
              render: (r) => <strong>{text(r, "title")}</strong>,
            },
            { label: "版本", render: (r) => `V${r.version}` },
            { label: "状态", render: (r) => <Status value={r.state} /> },
            { label: "创建时间", render: (r) => date(r.created_at) },
          ]}
          onOpen={(r) =>
            navigate(`/projects/${project.id}/requirements/${r.id}`)
          }
        />
      )}{" "}
      {create && (
        <Dialog title="新建需求" onClose={() => setCreate(false)}>
          <RequirementForm
            projectID={project.id}
            onDone={(r) => {
              setCreate(false);
              navigate(`/projects/${project.id}/requirements/${r.id}`);
            }}
          />
        </Dialog>
      )}
    </>
  );
}
function RequirementForm({
  projectID,
  previous,
  onDone,
}: {
  projectID: string;
  previous?: Row;
  onDone: (row: Row) => void;
}) {
  const { api } = useRuntime();
  const [files, setFiles] = useState<Row[]>([]);
  const source = useCollection(`/v1/projects/${projectID}/submissions`);
  const options =
    source.data?.pages
      .flatMap((p) => p.items)
      .map((r) => ({ value: r.id, label: text(r, "title") })) || [];
  return (
    <div className="stack">
      <Attachments projectID={projectID} value={files} onChange={setFiles} />
      <Form
        fields={[
          ...titleFields(previous),
          {
            name: "submission_id",
            label: "关联客户提交",
            type: "select",
            initial: previous?.submission_id,
            options,
          },
        ]}
        label={previous ? "建立新版本" : "保存需求草稿"}
        onSave={async (b) => {
          b.submission_id = b.submission_id || null;
          b.evidence = [
            ...rows(previous?.evidence),
            ...files.map((f) => ({ asset_version_id: f.id })),
          ];
          onDone(
            await api.write(
              previous
                ? `/v1/requirements/${previous.id}/versions`
                : `/v1/projects/${projectID}/requirements`,
              b,
              { revision: previous?.revision },
            ),
          );
        }}
      />
      {source.hasNextPage && (
        <button className="btn" onClick={() => void source.fetchNextPage()}>
          加载更多提交
        </button>
      )}
    </div>
  );
}
function RequirementDetail({
  row,
  canEdit,
  canManage,
}: {
  row: Row;
  canEdit: boolean;
  canManage: boolean;
}) {
  const [version, setVersion] = useState(false);
  const confirmations = rows(row.confirmations);
  const team = confirmations.some((c) => c.kind === "team");
  return (
    <>
      <div className="row">
        <h2 className="page-title grow">
          {text(row, "title")} · V{String(row.version)}
        </h2>
        <Status value={row.state} />
      </div>
      <Markdown>{text(row, "description")}</Markdown>
      <EvidenceLinks value={row.evidence} />
      <div className="row">
        {canEdit && ["draft", "clarification"].includes(text(row, "state")) && (
          <MutationButton
            label="提交团队确认"
            path={`/v1/requirements/${row.id}/state`}
            body={{ state: "pending_confirmation" }}
            options={{ revision: row.revision }}
          />
        )}
        {canEdit && row.state === "draft" && (
          <MutationButton
            label="标记待澄清"
            path={`/v1/requirements/${row.id}/state`}
            body={{ state: "clarification" }}
            options={{ revision: row.revision }}
          />
        )}
        {canManage && row.state === "pending_confirmation" && !team && (
          <MutationButton
            label="团队确认此版本"
            path={`/v1/requirements/${row.id}/team-confirm`}
            options={{ revision: row.revision }}
            confirm="确认此版本的范围和证据；之后才能发布给客户。"
          />
        )}
        {canManage &&
          row.state === "pending_confirmation" &&
          team &&
          !row.published_at && (
            <MutationButton
              label="发布给客户确认"
              path={`/v1/requirements/${row.id}/publish`}
              options={{ revision: row.revision }}
              primary
              confirm="将此固定版本发布给项目客户确认人。"
            />
          )}
        {canEdit && (
          <button className="btn" onClick={() => setVersion(true)}>
            建立新版本
          </button>
        )}
      </div>
      <h3>确认记录</h3>
      {Boolean(row.published_at) && (
        <p className="hint">已于 {date(row.published_at)} 发布给客户。</p>
      )}
      <Table
        items={confirmations}
        columns={[
          {
            label: "确认方",
            render: (r) => (r.kind === "team" ? "团队" : "客户"),
          },
          { label: "确认时间", render: (r) => date(r.created_at) },
        ]}
      />
      {version && (
        <Dialog title="建立需求新版本" onClose={() => setVersion(false)}>
          <RequirementForm
            projectID={text(row, "project_id")}
            previous={row}
            onDone={(r) => {
              setVersion(false);
              navigate(`/projects/${row.project_id}/requirements/${r.id}`);
            }}
          />
        </Dialog>
      )}
    </>
  );
}

export function Tasks({ project, itemID, canEdit }: ProjectProps) {
  const q = useResource<Row>(itemID ? `/v1/tasks/${itemID}` : undefined);
  const [create, setCreate] = useState(false);
  return (
    <>
      <Header
        title={itemID ? "任务详情" : "任务"}
        description="任务状态由协作者明确更新，终端结束不会自动标记完成。"
        back={itemID ? `/projects/${project.id}/tasks` : undefined}
        actions={
          !itemID &&
          canEdit && (
            <NewButton label="新增任务" onClick={() => setCreate(true)} />
          )
        }
      />
      {itemID ? (
        <QueryState query={q}>
          {(r) => <TaskDetail row={r} canEdit={canEdit} />}
        </QueryState>
      ) : (
        <Collection
          path={`/v1/projects/${project.id}/tasks`}
          columns={[
            {
              label: "任务",
              render: (r) => <strong>{text(r, "title")}</strong>,
            },
            { label: "状态", render: (r) => <Status value={r.state} /> },
            { label: "阻碍", render: (r) => text(r, "blocked_reason", "—") },
            { label: "创建时间", render: (r) => date(r.created_at) },
          ]}
          onOpen={(r) => navigate(`/projects/${project.id}/tasks/${r.id}`)}
        />
      )}{" "}
      {create && (
        <Dialog title="新增任务" wide onClose={() => setCreate(false)}>
          <TaskForm
            projectID={project.id}
            onDone={(r) => {
              setCreate(false);
              navigate(`/projects/${project.id}/tasks/${r.id}`);
            }}
          />
        </Dialog>
      )}
    </>
  );
}
function TaskForm({
  projectID,
  row,
  onDone,
}: {
  projectID: string;
  row?: Row;
  onDone: (r: Row) => void;
}) {
  const { api } = useRuntime();
  const [files, setFiles] = useState<Row[]>(
    ((row?.asset_version_ids as string[]) || []).map((id) => ({ id })),
  );
  const members = useCollection(
    `/v1/projects/${projectID}/member-options?purpose=assignee`,
  );
  const requirements = useCollection(
    !row ? `/v1/projects/${projectID}/requirements` : undefined,
  );
  const options =
    members.data?.pages
      .flatMap((p) => p.items)
      .map((r) => ({ value: r.id, label: text(r, "display_name") })) || [];
  return (
    <div className="stack">
      <Attachments projectID={projectID} value={files} onChange={setFiles} />
      <Form
        label={row ? "保存任务" : "创建任务"}
        fields={[
          ...titleFields(row).map((f) =>
            f.name === "description" ? { ...f, required: false } : f,
          ),
          {
            name: "assignee_id",
            label: "负责人",
            type: "select",
            initial: row?.assignee_id,
            options,
          },
          ...(row
            ? [
                {
                  name: "state",
                  label: "任务状态",
                  type: "select" as const,
                  initial: row.state,
                  required: true,
                  options: choice(taskStates(text(row, "state"))),
                },
                {
                  name: "blocked_reason",
                  label: "阻碍说明",
                  type: "textarea" as const,
                  initial: row.blocked_reason,
                  hint: "状态为“有阻碍”时必填。",
                },
              ]
            : [
                {
                  name: "requirement_version_id",
                  label: "关联需求版本",
                  type: "select" as const,
                  options:
                    requirements.data?.pages
                      .flatMap((p) => p.items)
                      .map((r) => ({
                        value: r.id,
                        label: `${text(r, "title")} · V${r.version}`,
                      })) || [],
                },
              ]),
        ]}
        onSave={async (b) => {
          b.assignee_id = b.assignee_id || null;
          if ("requirement_version_id" in b)
            b.requirement_version_id = b.requirement_version_id || null;
          b.asset_version_ids = files.map((f) => f.id);
          onDone(
            await api.write(
              row ? `/v1/tasks/${row.id}` : `/v1/projects/${projectID}/tasks`,
              b,
              { method: row ? "PATCH" : "POST", revision: row?.revision },
            ),
          );
        }}
      />
      {members.hasNextPage && (
        <button className="btn" onClick={() => void members.fetchNextPage()}>
          加载更多成员
        </button>
      )}
      {requirements.hasNextPage && (
        <button
          className="btn"
          onClick={() => void requirements.fetchNextPage()}
        >
          加载更多需求
        </button>
      )}
    </div>
  );
}
export const commitFields: Field[] = [
  { name: "repo_id", label: "仓库标识", required: true },
  { name: "remote", label: "Git 远端地址", required: true },
  {
    name: "commit_sha",
    label: "完整提交 SHA",
    required: true,
    min: 40,
    maxLength: 64,
  },
];
function TaskDetail({ row, canEdit }: { row: Row; canEdit: boolean }) {
  const { api } = useRuntime();
  const [mode, setMode] = useState<"edit" | "commit">();
  return (
    <>
      <div className="row">
        <h2 className="page-title grow">{text(row, "title")}</h2>
        <Status value={row.state} />
        {canEdit && (
          <button className="btn" onClick={() => setMode("edit")}>
            编辑任务
          </button>
        )}
      </div>
      <Markdown>{text(row, "description")}</Markdown>
      {row.blocked_reason && (
        <div className="alert alert-warn">{text(row, "blocked_reason")}</div>
      )}
      {row.requirement_version_id && (
        <a
          className="btn btn-ghost"
          href={route(
            `/projects/${row.project_id}/requirements/${row.requirement_version_id}`,
          )}
        >
          查看关联需求版本
        </a>
      )}
      <FixedFiles ids={row.asset_version_ids} />
      <div className="row">
        <h3 className="grow">关联提交</h3>
        {canEdit && (
          <button className="btn btn-sm" onClick={() => setMode("commit")}>
            补充 Git 提交
          </button>
        )}
      </div>
      <Table
        items={rows(row.commits)}
        columns={[
          { label: "仓库", render: (r) => text(r, "repo_id") },
          {
            label: "远端",
            render: (r) => <span className="mono">{text(r, "remote")}</span>,
          },
          {
            label: "提交",
            render: (r) => (
              <span className="mono">{text(r, "commit_sha")}</span>
            ),
          },
        ]}
      />
      {canEdit && (
        <a
          className="btn"
          href={route(`/projects/${row.project_id}/executions?task=${row.id}`)}
        >
          为此任务启动执行
        </a>
      )}
      {mode && (
        <Dialog
          title={mode === "edit" ? "编辑任务" : "关联 Git 提交"}
          wide
          onClose={() => setMode(undefined)}
        >
          {mode === "edit" ? (
            <TaskForm
              projectID={text(row, "project_id")}
              row={row}
              onDone={() => setMode(undefined)}
            />
          ) : (
            <Form
              fields={commitFields}
              label="关联提交"
              onSave={async (b) => {
                await api.write(`/v1/tasks/${row.id}/commits`, b, {
                  revision: row.revision,
                });
                setMode(undefined);
              }}
            />
          )}
        </Dialog>
      )}
    </>
  );
}

export function Submissions({ project, itemID, canEdit }: ProjectProps) {
  const q = useResource<Row>(itemID ? `/v1/submissions/${itemID}` : undefined);
  const [create, setCreate] = useState(false);
  return (
    <>
      <Header
        title={itemID ? "提交详情" : "客户提交"}
        description="原始提交与后续澄清分别保留。"
        back={itemID ? `/projects/${project.id}/submissions` : undefined}
        actions={
          !itemID &&
          canEdit && (
            <NewButton label="代录提交" onClick={() => setCreate(true)} />
          )
        }
      />
      {itemID ? (
        <QueryState query={q}>
          {(r) => <SubmissionDetail row={r} canEdit={canEdit} />}
        </QueryState>
      ) : (
        <Collection
          path={`/v1/projects/${project.id}/submissions`}
          columns={[
            { label: "提交", render: (r) => text(r, "title") },
            {
              label: "来源",
              render: (r) => (r.origin === "portal" ? "客户门户" : "内部代录"),
            },
            { label: "收到时间", render: (r) => date(r.created_at) },
          ]}
          onOpen={(r) =>
            navigate(`/projects/${project.id}/submissions/${r.id}`)
          }
        />
      )}{" "}
      {create && (
        <Dialog title="代录客户提交" onClose={() => setCreate(false)}>
          <SubmissionForm
            projectID={project.id}
            onDone={(r) => {
              setCreate(false);
              navigate(`/projects/${project.id}/submissions/${r.id}`);
            }}
          />
        </Dialog>
      )}
    </>
  );
}
function SubmissionForm({
  projectID,
  onDone,
}: {
  projectID: string;
  onDone: (row: Row) => void;
}) {
  const { api } = useRuntime();
  const [files, setFiles] = useState<Row[]>([]);
  return (
    <div className="stack">
      <Attachments projectID={projectID} value={files} onChange={setFiles} />
      <Form
        fields={[
          { name: "title", label: "标题", required: true },
          {
            name: "body",
            label: "客户原始描述",
            type: "textarea",
            required: true,
            maxLength: 100000,
          },
        ]}
        label="保存提交"
        onSave={async (b) =>
          onDone(
            await api.write(`/v1/projects/${projectID}/submissions`, {
              ...b,
              asset_version_ids: files.map((f) => f.id),
            }),
          )
        }
      />
    </div>
  );
}
function SubmissionDetail({ row, canEdit }: { row: Row; canEdit: boolean }) {
  const { api } = useRuntime();
  const [clarify, setClarify] = useState(false);
  return (
    <>
      <h2 className="page-title">{text(row, "title")}</h2>
      <Markdown>{text(row, "body")}</Markdown>
      <FixedFiles ids={row.asset_version_ids} />
      {row.duplicate_of && (
        <div className="alert">已识别为重复提交，原始内容仍然保留。</div>
      )}
      <div className="row">
        <h3 className="grow">澄清记录</h3>
        {canEdit && (
          <button className="btn btn-primary" onClick={() => setClarify(true)}>
            补充澄清
          </button>
        )}
      </div>
      <Collection
        path={`/v1/submissions/${row.id}/clarifications`}
        columns={[
          {
            label: "内容",
            render: (r) => <Markdown>{text(r, "body")}</Markdown>,
          },
          { label: "可见范围", render: (r) => <Status value={r.audience} /> },
          { label: "时间", render: (r) => date(r.created_at) },
        ]}
      />
      {clarify && (
        <Dialog title="补充澄清" onClose={() => setClarify(false)}>
          <Form
            fields={[
              {
                name: "body",
                label: "澄清内容",
                type: "textarea",
                required: true,
                maxLength: 20000,
              },
              {
                name: "audience",
                label: "可见范围",
                type: "select",
                initial: "internal",
                required: true,
                options: [
                  { value: "internal", label: "仅内部" },
                  { value: "customer", label: "客户可见" },
                ],
              },
            ]}
            label="保存澄清"
            onSave={async (b) => {
              await api.write(`/v1/submissions/${row.id}/clarifications`, b, {
                revision: row.revision,
              });
              setClarify(false);
            }}
          />
        </Dialog>
      )}
    </>
  );
}

export function Materials({ project, canEdit }: ProjectProps) {
  const { api, actor } = useRuntime();
  const [open, setOpen] = useState(false);
  const canPublish = actor.is_admin || project.my_role === "owner";
  return (
    <>
      <Header
        title="材料请求"
        description="明确向客户索取的材料，以及是否已经补齐。"
        actions={
          canPublish && (
            <NewButton label="请求材料" onClick={() => setOpen(true)} />
          )
        }
      />
      <Collection
        path={`/v1/projects/${project.id}/material-requests`}
        columns={[
          {
            label: "请求",
            render: (r) => (
              <div>
                <strong>{text(r, "title")}</strong>
                <Markdown>{text(r, "instructions")}</Markdown>
              </div>
            ),
          },
          { label: "状态", render: (r) => <Status value={r.state} /> },
          {
            label: "操作",
            render: (r) =>
              canPublish && r.state === "open" ? (
                <div className="row">
                  <MutationButton
                    label="已补齐"
                    path={`/v1/material-requests/${r.id}/close`}
                    body={{ state: "fulfilled" }}
                    options={{ revision: r.revision }}
                  />
                  <MutationButton
                    label="取消请求"
                    path={`/v1/material-requests/${r.id}/close`}
                    body={{ state: "cancelled" }}
                    options={{ revision: r.revision }}
                    confirm="取消后客户仍可查看该请求的历史记录。"
                  />
                </div>
              ) : (
                "—"
              ),
          },
        ]}
      />
      {open && (
        <Dialog title="请求客户补充材料" onClose={() => setOpen(false)}>
          <Form
            fields={[
              { name: "title", label: "材料名称", required: true },
              {
                name: "instructions",
                label: "需要哪些内容",
                type: "textarea",
                required: true,
                maxLength: 20000,
              },
            ]}
            label="发送材料请求"
            onSave={async (b) => {
              await api.write(
                `/v1/projects/${project.id}/material-requests`,
                b,
              );
              setOpen(false);
            }}
          />
        </Dialog>
      )}
    </>
  );
}

export function Releases({
  project,
  itemID,
  canEdit,
  canManage,
}: ProjectProps) {
  const q = useResource<Row>(itemID ? `/v1/releases/${itemID}` : undefined);
  const [create, setCreate] = useState(false);
  return (
    <>
      <Header
        title={itemID ? "交付详情" : "交付"}
        description="文件、需求和 Git 提交冻结为固定清单后发布，验收绑定清单指纹。"
        back={itemID ? `/projects/${project.id}/releases` : undefined}
        actions={
          !itemID &&
          canEdit && (
            <NewButton label="新建交付" onClick={() => setCreate(true)} />
          )
        }
      />
      {itemID ? (
        <QueryState query={q}>
          {(r) => (
            <ReleaseDetail row={r} canEdit={canEdit} canManage={!!canManage} />
          )}
        </QueryState>
      ) : (
        <Collection
          path={`/v1/projects/${project.id}/releases`}
          columns={[
            { label: "交付", render: (r) => text(r, "title") },
            { label: "状态", render: (r) => <Status value={r.state} /> },
            { label: "发布时间", render: (r) => date(r.published_at) },
          ]}
          onOpen={(r) => navigate(`/projects/${project.id}/releases/${r.id}`)}
        />
      )}{" "}
      {create && (
        <Dialog title="新建交付" wide onClose={() => setCreate(false)}>
          <ReleaseForm
            projectID={project.id}
            onDone={(r) => {
              setCreate(false);
              navigate(`/projects/${project.id}/releases/${r.id}`);
            }}
          />
        </Dialog>
      )}
    </>
  );
}
function ReleaseForm({
  projectID,
  row,
  onDone,
}: {
  projectID: string;
  row?: Row;
  onDone: (r: Row) => void;
}) {
  const { api } = useRuntime();
  const manifest = object(row?.manifest);
  const [files, setFiles] = useState<Row[]>(
    ((manifest.asset_version_ids as string[]) || []).map((id) => ({ id })),
  );
  const [commits, setCommits] = useState<Row[]>(rows(manifest.commits));
  const [commit, setCommit] = useState(false);
  const reqs = useCollection(`/v1/projects/${projectID}/requirements`);
  const audience = useCollection(
    `/v1/projects/${projectID}/member-options?purpose=conversation&kind=customer`,
  );
  return (
    <div className="stack">
      <Attachments projectID={projectID} value={files} onChange={setFiles} />
      <div className="row">
        <strong className="grow">Git 提交 {commits.length} 项</strong>
        <button className="btn btn-sm" onClick={() => setCommit(true)}>
          添加提交
        </button>
      </div>
      {commits.map((c, i) => (
        <div className="row" key={i}>
          <span className="mono grow">
            {text(c, "repo_id")} · {text(c, "commit_sha").slice(0, 12)}
          </span>
          <button
            className="btn btn-ghost"
            onClick={() => setCommits(commits.filter((_, n) => n !== i))}
          >
            移除
          </button>
        </div>
      ))}
      <Form
        label="保存交付草稿"
        fields={[
          {
            name: "title",
            label: "交付名称",
            required: true,
            initial: row?.title,
          },
          {
            name: "notes",
            label: "交付说明",
            type: "textarea",
            initial: row?.notes,
          },
          {
            name: "requirement_version_ids",
            label: "包含的需求版本",
            type: "multiselect",
            initial: manifest.requirement_version_ids || [],
            options:
              reqs.data?.pages
                .flatMap((p) => p.items)
                .map((r) => ({
                  value: r.id,
                  label: `${text(r, "title")} · V${r.version}`,
                })) || [],
          },
          {
            name: "audience_principal_ids",
            label: "可查看交付的客户",
            type: "multiselect",
            initial: row?.audience_principal_ids || [],
            options:
              audience.data?.pages
                .flatMap((p) => p.items)
                .map((r) => ({
                  value: r.id,
                  label: text(r, "display_name"),
                })) || [],
            hint: "留空表示发布给全部当前客户成员。",
          },
        ]}
        onSave={async (b) =>
          onDone(
            await api.write(
              row
                ? `/v1/releases/${row.id}`
                : `/v1/projects/${projectID}/releases`,
              { ...b, asset_version_ids: files.map((f) => f.id), commits },
              { method: row ? "PUT" : "POST", revision: row?.revision },
            ),
          )
        }
      />
      {reqs.hasNextPage && (
        <button className="btn" onClick={() => void reqs.fetchNextPage()}>
          加载更多需求
        </button>
      )}
      {audience.hasNextPage && (
        <button className="btn" onClick={() => void audience.fetchNextPage()}>
          加载更多客户
        </button>
      )}
      {commit && (
        <Dialog title="添加固定 Git 提交" onClose={() => setCommit(false)}>
          <Form
            fields={commitFields}
            label="加入清单"
            onSave={async (b) => {
              setCommits([...commits, b as Row]);
              setCommit(false);
            }}
          />
        </Dialog>
      )}
    </div>
  );
}
function ReleaseDetail({
  row,
  canEdit,
  canManage,
}: {
  row: Row;
  canEdit: boolean;
  canManage: boolean;
}) {
  const [edit, setEdit] = useState(false);
  const manifest = object(row.manifest);
  return (
    <>
      <div className="row">
        <h2 className="page-title grow">{text(row, "title")}</h2>
        <Status value={row.state} />
      </div>
      <Markdown>{text(row, "notes")}</Markdown>
      <AcceptanceDetails value={row.acceptance} />
      {row.state === "draft" &&
        !rows(manifest.commits).length &&
        !((manifest.asset_version_ids as string[]) || []).length && (
          <p className="hint">
            添加至少一个固定文件版本或 Git 提交后，才能冻结交付。
          </p>
        )}
      <FixedFiles
        files={Array.isArray(manifest.files) ? rows(manifest.files) : undefined}
        ids={manifest.asset_version_ids}
      />
      <Table
        items={rows(manifest.requirements)}
        columns={[
          { label: "包含的需求", render: (r) => text(r, "title") },
          { label: "版本", render: (r) => `V${r.version}` },
        ]}
      />
      <Table
        items={rows(manifest.commits)}
        columns={[
          { label: "仓库", render: (r) => text(r, "repo_id") },
          {
            label: "固定提交",
            render: (r) => (
              <span className="mono">{text(r, "commit_sha")}</span>
            ),
          },
        ]}
      />
      {row.manifest_sha256 && (
        <div className="field">
          <span className="label">交付清单 SHA-256</span>
          <code className="mono">{text(row, "manifest_sha256")}</code>
        </div>
      )}
      <div className="row">
        {canEdit && row.state === "draft" && (
          <button className="btn" onClick={() => setEdit(true)}>
            编辑草稿
          </button>
        )}
        {canManage && row.state === "draft" && (
          <MutationButton
            label="冻结交付清单"
            disabled={
              !rows(manifest.commits).length &&
              !((manifest.asset_version_ids as string[]) || []).length
            }
            path={`/v1/releases/${row.id}/freeze`}
            options={{ revision: row.revision }}
            confirm="冻结会锁定所有文件版本、需求版本和提交，之后不能修改这个交付。"
          />
        )}
        {canManage && row.state === "frozen" && (
          <MutationButton
            label="发布交付给客户"
            primary
            path={`/v1/releases/${row.id}/publish`}
            options={{ revision: row.revision }}
            confirm="将冻结清单发布给指定客户，客户可查看、下载和验收。"
          />
        )}
      </div>
      {edit && (
        <Dialog title="编辑交付草稿" wide onClose={() => setEdit(false)}>
          <ReleaseForm
            projectID={text(row, "project_id")}
            row={row}
            onDone={() => setEdit(false)}
          />
        </Dialog>
      )}
    </>
  );
}

export function ScopeChanges({ project, canEdit, canManage }: ProjectProps) {
  const { api } = useRuntime();
  const [open, setOpen] = useState(false);
  const reqs = useCollection(`/v1/projects/${project.id}/requirements`);
  const options =
    reqs.data?.pages
      .flatMap((p) => p.items)
      .map((r) => ({
        value: r.id,
        label: `${text(r, "title")} · V${r.version}`,
      })) || [];
  return (
    <>
      <Header
        title="范围变更"
        description="对照两个固定需求版本，保留变更理由和负责人决策。"
        actions={
          canEdit && (
            <NewButton label="提出范围变更" onClick={() => setOpen(true)} />
          )
        }
      />
      <Collection
        path={`/v1/projects/${project.id}/scope-changes`}
        columns={[
          {
            label: "变更理由",
            render: (r) => <Markdown>{text(r, "reason")}</Markdown>,
          },
          {
            label: "版本对照",
            render: (r) => (
              <div className="stack">
                <a
                  href={route(
                    `/projects/${project.id}/requirements/${r.from_version_id}`,
                  )}
                >
                  原版本
                </a>
                <a
                  href={route(
                    `/projects/${project.id}/requirements/${r.to_version_id}`,
                  )}
                >
                  新版本
                </a>
              </div>
            ),
          },
          { label: "状态", render: (r) => <Status value={r.state} /> },
          {
            label: "决策",
            render: (r) =>
              canManage && r.state === "proposed" ? (
                <div className="row">
                  <MutationButton
                    label="批准"
                    path={`/v1/scope-changes/${r.id}/decision`}
                    body={{ state: "approved" }}
                    options={{ revision: r.revision }}
                    confirm="确认接受此项范围变更。"
                  />
                  <MutationButton
                    label="拒绝"
                    path={`/v1/scope-changes/${r.id}/decision`}
                    body={{ state: "rejected" }}
                    options={{ revision: r.revision }}
                  />
                </div>
              ) : (
                "—"
              ),
          },
        ]}
      />
      {open && (
        <Dialog title="提出范围变更" onClose={() => setOpen(false)}>
          <Form
            fields={[
              {
                name: "from_version_id",
                label: "原需求版本",
                type: "select",
                required: true,
                options,
              },
              {
                name: "to_version_id",
                label: "新需求版本",
                type: "select",
                required: true,
                options,
              },
              {
                name: "reason",
                label: "变更原因与影响",
                type: "textarea",
                required: true,
              },
            ]}
            label="提出变更"
            onSave={async (b) => {
              await api.write(`/v1/projects/${project.id}/scope-changes`, b);
              setOpen(false);
            }}
          />
          {reqs.hasNextPage && (
            <button className="btn" onClick={() => void reqs.fetchNextPage()}>
              加载更多需求
            </button>
          )}
        </Dialog>
      )}
    </>
  );
}

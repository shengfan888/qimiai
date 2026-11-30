import { AcceptanceDetails } from "../../../packages/workbench/src/acceptance";
import { useState } from "react";
import { Bell, FolderOpen, Mail, Settings } from "lucide-react";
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
  useRoute,
  useRuntime,
} from "../../../packages/workbench/src/runtime";
import {
  Collection,
  Dialog,
  Empty,
  ErrorNotice,
  Form,
  Frame,
  Header,
  Markdown,
  MutationButton,
  QueryState,
  Status,
  Table,
  date,
} from "../../../packages/workbench/src/ui";
import { Attachments, FixedFiles } from "../../../packages/workbench/src/files";
import { ConversationThread } from "../../../packages/workbench/src/conversation";
import { Notifications } from "../../../packages/workbench/src/notifications";

export function PortalApp() {
  const url = useRoute();
  const parts = url.pathname.split("/").filter(Boolean);
  let content: React.ReactNode;
  if (!parts.length || (parts[0] === "projects" && !parts[1]))
    content = <Projects />;
  else if (parts[0] === "projects" && /^[0-9a-f-]{36}$/i.test(parts[1]))
    content = (
      <Project id={parts[1]} tab={parts[2] || "overview"} itemID={parts[3]} />
    );
  else if (parts[0] === "notifications") content = <Notifications />;
  else if (parts[0] === "invitations") content = <Invitation />;
  else if (parts[0] === "settings") content = <Preferences />;
  else
    content = (
      <Empty
        title="页面不存在或不可访问"
        detail="请从导航进入已获授权的项目。"
      />
    );
  return (
    <Frame
      title="客户协作空间"
      navigation={[
        {
          href: "/projects",
          label: "我的项目",
          icon: <FolderOpen className="i" />,
        },
        { href: "/notifications", label: "通知", icon: <Bell className="i" /> },
        {
          href: "/invitations",
          label: "接受邀请",
          icon: <Mail className="i" />,
        },
        {
          href: "/settings",
          label: "账号设置",
          icon: <Settings className="i" />,
        },
      ]}
    >
      {content}
    </Frame>
  );
}
function Projects() {
  return (
    <>
      <Header
        title="我的项目"
        description="查看已发布进度，补充资料，并确认需求与交付。"
      />
      <Collection
        path="/v1/portal/projects"
        columns={[
          {
            label: "项目",
            render: (r) => (
              <div>
                <strong>{text(r, "name")}</strong>
                <p className="cell-sub">{text(r, "summary")}</p>
              </div>
            ),
          },
          { label: "状态", render: (r) => <Status value={r.status} /> },
          { label: "最近发布", render: (r) => date(r.published_at) },
        ]}
        onOpen={(r) => navigate(`/projects/${r.id}`)}
      />
      <p className="hint">
        收到邀请后，请先在“接受邀请”中输入邀请码。项目进度发布后会出现在这里。
      </p>
    </>
  );
}
function Project({
  id,
  tab,
  itemID,
}: {
  id: string;
  tab: string;
  itemID?: string;
}) {
  const q = useResource<Row>(`/v1/portal/projects/${id}`);
  return (
    <QueryState query={q}>
      {(project) => {
        const tabs = [
          ["overview", "进度"],
          ["requirements", "需求确认"],
          ["submissions", "我的提交"],
          ["materials", "材料请求"],
          ["releases", "交付验收"],
          ["conversations", "讨论"],
        ];
        let body: React.ReactNode;
        if (tab === "overview") body = <Overview project={project} />;
        else if (tab === "requirements")
          body = <Requirements project={project} itemID={itemID} />;
        else if (tab === "submissions")
          body = <Submissions project={project} itemID={itemID} />;
        else if (tab === "materials") body = <Materials project={project} />;
        else if (tab === "releases")
          body = <Releases project={project} itemID={itemID} />;
        else if (tab === "conversations")
          body = <Conversations project={project} itemID={itemID} />;
        else body = <Empty title="没有这个项目页面" />;
        return (
          <>
            <Header
              title={text(project, "name")}
              description={`上次进度发布于 ${date(project.published_at)}`}
              back="/projects"
              actions={<Status value={project.status} />}
            />
            <nav className="tabs" aria-label="项目栏目">
              {tabs.map(([key, label]) => (
                <a
                  className="tab"
                  key={key}
                  href={route(`/projects/${id}/${key}`)}
                  aria-current={tab === key ? "page" : undefined}
                >
                  {label}
                </a>
              ))}
            </nav>
            <section className="stack" key={`${id}/${tab}/${itemID || ""}`}>
              {body}
            </section>
          </>
        );
      }}
    </QueryState>
  );
}
function Overview({ project }: { project: Row }) {
  const { api } = useRuntime();
  const [error, setError] = useState<unknown>();
  const [busy, setBusy] = useState(false);
  async function download() {
    setBusy(true);
    setError(undefined);
    try {
      const data = await api.read(`/v1/portal/projects/${project.id}/export`);
      const url = URL.createObjectURL(
        new Blob([JSON.stringify(data, null, 2)], { type: "application/json" }),
      );
      const link = document.createElement("a");
      link.href = url;
      link.download = `project-${project.id.slice(-8)}.json`;
      link.click();
      setTimeout(() => URL.revokeObjectURL(url), 1000);
    } catch (e) {
      setError(e);
    } finally {
      setBusy(false);
    }
  }
  return (
    <>
      <Header
        title="项目进度"
        actions={
          <button
            className="btn"
            disabled={busy}
            onClick={() => void download()}
          >
            {busy ? "准备导出…" : "导出我的项目资料"}
          </button>
        }
      />
      <ErrorNotice error={error} />
      <Markdown>
        {text(project, "summary", "项目负责人尚未发布进度说明。")}
      </Markdown>
      <h3>已发布里程碑</h3>
      <Table
        items={rows(project.milestones)}
        columns={[
          {
            label: "里程碑",
            render: (r) => (
              <div>
                {text(r, "title")}
                <p className="cell-sub">{text(r, "description")}</p>
              </div>
            ),
          },
          { label: "进度", render: (r) => <Status value={r.status} /> },
          { label: "计划时间", render: (r) => date(r.due_at) },
        ]}
      />
      <h3>项目联系人</h3>
      <Collection
        path={`/v1/portal/projects/${project.id}/contacts`}
        columns={[
          { label: "联系人", render: (r) => text(r, "display_name") },
          {
            label: "联络",
            render: (r) => (
              <MutationButton
                label="发起私聊"
                path={`/v1/portal/projects/${project.id}/conversations/private`}
                body={{ contact_id: r.id }}
                onDone={(c) =>
                  navigate(`/projects/${project.id}/conversations/${c.id}`)
                }
              />
            ),
          },
        ]}
      />
    </>
  );
}
function Requirements({ project, itemID }: { project: Row; itemID?: string }) {
  const q = useResource<Row>(
    itemID ? `/v1/portal/requirements/${itemID}` : undefined,
  );
  const canConfirm = project.my_role === "customer_confirmer";
  return (
    <>
      <Header
        title={itemID ? "确认需求版本" : "需求确认"}
        description="确认仅针对当前显示的固定版本，新版本需要重新确认。"
        back={itemID ? `/projects/${project.id}/requirements` : undefined}
      />
      {itemID ? (
        <QueryState query={q}>
          {(r) => (
            <div className="stack">
              <div className="row">
                <h2 className="page-title grow">
                  {text(r, "title")} · V{String(r.version)}
                </h2>
                <Status value={r.state} />
              </div>
              <Markdown>{text(r, "description")}</Markdown>
              {r.confirmed_at ? (
                <p className="alert alert-ok">
                  已确认于 {date(r.confirmed_at)}
                </p>
              ) : r.state === "pending_confirmation" && canConfirm ? (
                <MutationButton
                  label="确认此需求版本"
                  primary
                  path={`/v1/portal/requirements/${r.id}/confirm`}
                  options={{ revision: r.revision }}
                  confirm={`确认已阅读并同意「${text(r, "title")}」V${r.version} 的范围与说明。此决定会通知项目负责人。`}
                />
              ) : (
                <p className="hint">
                  {canConfirm
                    ? "此版本当前不可确认。"
                    : "你的角色可提交与讨论，确认需由项目客户确认人完成。"}
                </p>
              )}
            </div>
          )}
        </QueryState>
      ) : (
        <Collection
          path={`/v1/portal/projects/${project.id}/requirements`}
          columns={[
            { label: "需求", render: (r) => text(r, "title") },
            { label: "版本", render: (r) => `V${r.version}` },
            { label: "状态", render: (r) => <Status value={r.state} /> },
            { label: "发布时间", render: (r) => date(r.published_at) },
          ]}
          onOpen={(r) =>
            navigate(`/projects/${project.id}/requirements/${r.id}`)
          }
        />
      )}
    </>
  );
}
function Submissions({ project, itemID }: { project: Row; itemID?: string }) {
  const q = useResource<Row>(
    itemID ? `/v1/portal/submissions/${itemID}` : undefined,
  );
  const [open, setOpen] = useState(false);
  return (
    <>
      <Header
        title={itemID ? "我的提交详情" : "我的提交"}
        description="提交内容与后续澄清保留在同一条记录中。"
        back={itemID ? `/projects/${project.id}/submissions` : undefined}
        actions={
          !itemID && (
            <button className="btn btn-primary" onClick={() => setOpen(true)}>
              提交需求或资料
            </button>
          )
        }
      />
      {itemID ? (
        <QueryState query={q}>{(r) => <SubmissionDetail row={r} />}</QueryState>
      ) : (
        <Collection
          path={`/v1/portal/projects/${project.id}/submissions`}
          columns={[
            { label: "标题", render: (r) => text(r, "title") },
            { label: "状态", render: (r) => <Status value={r.state} /> },
            { label: "提交时间", render: (r) => date(r.created_at) },
          ]}
          onOpen={(r) =>
            navigate(`/projects/${project.id}/submissions/${r.id}`)
          }
        />
      )}{" "}
      {open && (
        <Dialog title="提交需求或资料" onClose={() => setOpen(false)}>
          <SubmissionForm
            projectID={project.id}
            onDone={(r) => {
              setOpen(false);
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
  materialID,
  onDone,
}: {
  projectID: string;
  materialID?: string;
  onDone: (r: Row) => void;
}) {
  const { api } = useRuntime();
  const [files, setFiles] = useState<Row[]>([]);
  return (
    <div className="stack">
      <Attachments
        projectID={projectID}
        value={files}
        onChange={setFiles}
        allowExisting={false}
      />
      <Form
        label="确认提交"
        fields={[
          { name: "title", label: "标题", required: true },
          {
            name: "body",
            label: "描述与补充说明",
            type: "textarea",
            required: true,
            maxLength: 100000,
          },
        ]}
        onSave={async (b) =>
          onDone(
            await api.write(`/v1/portal/projects/${projectID}/submissions`, {
              ...b,
              asset_version_ids: files.map((f) => f.id),
              material_request_id: materialID || null,
            }),
          )
        }
      />
    </div>
  );
}
function SubmissionDetail({ row }: { row: Row }) {
  const { api } = useRuntime();
  const [open, setOpen] = useState(false);
  return (
    <>
      <h2 className="page-title">{text(row, "title")}</h2>
      <Markdown>{text(row, "body")}</Markdown>
      <FixedFiles ids={row.asset_version_ids} receiptOnly />
      {row.duplicate_of && (
        <div className="alert">这是已识别的重复提交，原始内容仍然保留。</div>
      )}
      <div className="row">
        <h3 className="grow">澄清记录</h3>
        <button className="btn btn-primary" onClick={() => setOpen(true)}>
          补充说明
        </button>
      </div>
      <Table
        items={rows(row.clarifications)}
        columns={[
          {
            label: "说明",
            render: (r) => <Markdown>{text(r, "body")}</Markdown>,
          },
          { label: "时间", render: (r) => date(r.created_at) },
        ]}
      />
      {open && (
        <Dialog title="补充提交说明" onClose={() => setOpen(false)}>
          <Form
            fields={[
              {
                name: "body",
                label: "补充内容",
                type: "textarea",
                required: true,
                maxLength: 20000,
              },
            ]}
            label="保存补充说明"
            onSave={async (b) => {
              await api.write(
                `/v1/portal/submissions/${row.id}/clarifications`,
                b,
                { revision: row.revision },
              );
              setOpen(false);
            }}
          />
        </Dialog>
      )}
    </>
  );
}
function Materials({ project }: { project: Row }) {
  const [selected, setSelected] = useState<Row>();
  return (
    <>
      <Header title="材料请求" description="根据负责人列出的说明补充材料。" />
      <Collection
        path={`/v1/portal/projects/${project.id}/material-requests`}
        columns={[
          {
            label: "需要补充",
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
              r.state === "open" ? (
                <button className="btn" onClick={() => setSelected(r)}>
                  补交材料
                </button>
              ) : null,
          },
        ]}
      />
      {selected && (
        <Dialog
          title={`补交：${text(selected, "title")}`}
          onClose={() => setSelected(undefined)}
        >
          <SubmissionForm
            projectID={project.id}
            materialID={selected.id}
            onDone={(r) => {
              setSelected(undefined);
              navigate(`/projects/${project.id}/submissions/${r.id}`);
            }}
          />
        </Dialog>
      )}
    </>
  );
}
function Releases({ project, itemID }: { project: Row; itemID?: string }) {
  const q = useResource<Row>(
    itemID ? `/v1/portal/releases/${itemID}` : undefined,
  );
  return (
    <>
      <Header
        title={itemID ? "固定交付验收" : "交付验收"}
        description="验收决定绑定文件、需求与提交组成的固定清单。"
        back={itemID ? `/projects/${project.id}/releases` : undefined}
      />
      {itemID ? (
        <QueryState query={q}>
          {(r) => (
            <ReleaseDetail
              row={r}
              canConfirm={project.my_role === "customer_confirmer"}
            />
          )}
        </QueryState>
      ) : (
        <Collection
          path={`/v1/portal/projects/${project.id}/releases`}
          columns={[
            { label: "交付", render: (r) => text(r, "title") },
            { label: "状态", render: (r) => <Status value={r.state} /> },
            { label: "发布时间", render: (r) => date(r.published_at) },
          ]}
          onOpen={(r) => navigate(`/projects/${project.id}/releases/${r.id}`)}
        />
      )}
    </>
  );
}
function ReleaseDetail({ row, canConfirm }: { row: Row; canConfirm: boolean }) {
  const { api } = useRuntime();
  const [decision, setDecision] = useState<"accept" | "reject">();
  const manifest = object(row.manifest);
  return (
    <>
      <div className="row">
        <h2 className="page-title grow">{text(row, "title")}</h2>
        <Status value={row.state} />
      </div>
      <Markdown>{text(row, "notes")}</Markdown>
      <AcceptanceDetails value={row.acceptance} />
      <h3>固定版本文件</h3>
      <FixedFiles files={rows(manifest.files)} />
      <h3>包含的需求</h3>
      <Table
        items={rows(manifest.requirements)}
        columns={[
          {
            label: "需求",
            render: (r) => (
              <a
                href={route(`/projects/${row.project_id}/requirements/${r.id}`)}
              >
                {text(r, "title")}
              </a>
            ),
          },
          { label: "版本", render: (r) => `V${r.version}` },
        ]}
      />
      <h3>代码提交</h3>
      <Table
        items={rows(manifest.commits)}
        columns={[
          { label: "仓库", render: (r) => text(r, "repo_id") },
          {
            label: "完整提交",
            render: (r) => <code>{text(r, "commit_sha")}</code>,
          },
        ]}
      />
      <div className="field">
        <span className="label">本次交付清单 SHA-256</span>
        <code className="mono">{text(row, "manifest_sha256")}</code>
      </div>
      {canConfirm && row.state === "published" ? (
        <div className="row">
          <button
            className="btn btn-primary"
            onClick={() => setDecision("accept")}
          >
            通过验收
          </button>
          <button className="btn" onClick={() => setDecision("reject")}>
            提出退回
          </button>
        </div>
      ) : (
        <p className="hint">
          {canConfirm
            ? "此交付已有验收决定。"
            : "验收决定需由项目客户确认人完成。"}
        </p>
      )}
      {decision && (
        <Dialog
          title={
            decision === "accept" ? "确认通过此固定交付" : "退回此固定交付"
          }
          onClose={() => setDecision(undefined)}
        >
          <Form
            fields={[
              {
                name: "comment",
                label: decision === "accept" ? "验收备注" : "需要调整的内容",
                type: "textarea",
                required: decision === "reject",
                maxLength: 20000,
              },
            ]}
            label={decision === "accept" ? "确认通过验收" : "确认退回"}
            description="提交后该交付的验收决定固定保留。后续改进会以新的交付继续。"
            onSave={async (b) => {
              await api.write(
                `/v1/portal/releases/${row.id}/acceptance`,
                { ...b, decision, manifest_sha256: row.manifest_sha256 },
                { revision: row.revision },
              );
              setDecision(undefined);
            }}
          />
        </Dialog>
      )}
    </>
  );
}
function Conversations({ project, itemID }: { project: Row; itemID?: string }) {
  const [open, setOpen] = useState(false);
  if (itemID)
    return (
      <ConversationThread
        id={itemID}
        projectID={project.id}
        sources={[
          {
            kind: "requirement_version",
            label: "需求",
            path: `/v1/portal/projects/${project.id}/requirements`,
          },
          {
            kind: "release",
            label: "交付",
            path: `/v1/portal/projects/${project.id}/releases`,
          },
        ]}
      />
    );
  return (
    <>
      <Header
        title="项目讨论"
        description="只显示你参与的客户讨论与私聊。"
        actions={
          <button className="btn btn-primary" onClick={() => setOpen(true)}>
            联系项目成员
          </button>
        }
      />
      <Collection
        path={`/v1/portal/projects/${project.id}/conversations`}
        columns={[
          { label: "讨论", render: (r) => text(r, "title") },
          {
            label: "类型",
            render: (r) =>
              r.kind === "customer_private" ? "私聊" : "客户群组",
          },
          { label: "创建时间", render: (r) => date(r.created_at) },
        ]}
        onOpen={(r) =>
          navigate(`/projects/${project.id}/conversations/${r.id}`)
        }
      />
      {open && (
        <Dialog title="联系项目成员" onClose={() => setOpen(false)}>
          <Collection
            path={`/v1/portal/projects/${project.id}/contacts`}
            columns={[
              { label: "联系人", render: (r) => text(r, "display_name") },
              {
                label: "操作",
                render: (r) => (
                  <MutationButton
                    label="发起私聊"
                    path={`/v1/portal/projects/${project.id}/conversations/private`}
                    body={{ contact_id: r.id }}
                    onDone={(c) => {
                      setOpen(false);
                      navigate(`/projects/${project.id}/conversations/${c.id}`);
                    }}
                  />
                ),
              },
            ]}
          />
        </Dialog>
      )}
    </>
  );
}
function Invitation() {
  const { api } = useRuntime();
  const [accepted, setAccepted] = useState<Row>();
  return (
    <>
      <Header
        title="接受项目邀请"
        description="请使用收到邀请时对应的已验证邮箱登录。"
      />
      {accepted ? (
        <div className="alert alert-ok">
          已加入项目。<a href={route("/projects")}>返回项目列表</a>
          ；项目负责人发布进度后即可查看。
        </div>
      ) : (
        <Form
          fields={[
            {
              name: "code",
              label: "邀请码",
              type: "textarea",
              required: true,
              maxLength: 200,
            },
          ]}
          label="接受邀请"
          onSave={async (b) =>
            setAccepted(
              await api.write("/v1/portal/invitations/accept", {
                code: String(b.code).trim(),
              }),
            )
          }
        />
      )}
    </>
  );
}
function Preferences() {
  const { api, actor } = useRuntime();
  const q = useResource<Row>("/v1/portal/notifications/email-preference");
  return (
    <>
      <Header title="账号设置" description={actor.display_name} />
      <QueryState query={q}>
        {(p) => (
          <Form
            key={p.revision}
            fields={[
              {
                name: "enabled",
                label: "自愿接收每日通知摘要邮件",
                type: "checkbox",
                initial: p.enabled,
              },
            ]}
            description={`投递状态：${({ disabled: "管理员尚未启用邮件", not_configured: "邮件服务尚未配置", ready: "可以投递", opted_out: "未订阅" } as Record<string, string>)[text(p, "delivery_status")] || text(p, "delivery_status")}。摘要仅提示待办，不包含项目正文。`}
            label="保存邮件偏好"
            onSave={async (b) => {
              await api.write("/v1/portal/notifications/email-preference", b, {
                method: "PUT",
                revision: p.revision,
              });
            }}
          />
        )}
      </QueryState>
    </>
  );
}

import { useState } from "react";
import { ArrowRight, CheckCircle2, FolderOpen, Inbox, Plus } from "lucide-react";
import {
  object,
  rows,
  text,
  type Row,
  type Page,
} from "../../../packages/workbench/src/api";
import {
  navigate,
  route,
  useCollection,
  useResource,
  useRuntime,
  useRoute,
} from "../../../packages/workbench/src/runtime";
import { workbenchNative } from '../../../packages/workbench/src/native';
import {
  Collection,
  Dialog,
  Empty,
  ErrorNotice,
  Fields,
  Form,
  Header,
  Markdown,
  MutationButton,
  QueryState,
  Status,
  Table,
  date,
  type Field,
} from "../../../packages/workbench/src/ui";
import {
  Requirements,
  Tasks,
  Submissions,
  Materials,
  Releases,
  ScopeChanges,
} from "./Work";
import {
  Assets,
  Intelligence,
  Executions,
  ProjectSettings,
} from "./ProjectTools";
import { Conversations } from "./Conversations";
import { useQuickCapture } from "./QuickCapture";
export function Dashboard() {
  const { api, actor } = useRuntime();
  const quick = useQuickCapture();
  const projects = useResource<Page>(api.path('/projects?limit=4'));
  const inbox = useResource<Page>('/v1/inbox?order=recent&limit=12');
  const notices = useResource<Page>(api.path('/notifications?unread_only=true&limit=5'));
  return <>
    <Header title="我的工作" description={`${actor.display_name}，先把眼前的内容留下来，项目归属可以稍后决定。`} />
    <div className="home-flow">
      <section className="home-continue card">
        <div className="stack grow"><span className="eyebrow">继续手头的事</span>
          <h2 className="form-section-title">{quick.draft.note ? quick.draft.title || quick.draft.note.split('\n')[0].slice(0, 60) : '想到什么，随手写下来'}</h2>
          <p className="text-2">{quick.draft.note ? `${quick.draft.dirty ? '本地草稿' : '已保存文稿'} · ${date(new Date(quick.draft.updatedAt).toISOString())}` : '顶部的录音、录屏、导入和写资料，在任何页面都可直接使用。'}</p>
        </div>
        <button className="btn btn-primary" onClick={() => quick.open('note')}>{quick.draft.note ? '继续编辑' : '写下第一条'}<ArrowRight className="i" /></button>
      </section>
      <div className="grid" data-detail>
        <section className="stack"><div className="row"><h2 className="page-title">最近待整理</h2><span className="grow" /><a className="btn btn-ghost" href={route('/inbox')}>全部资料<ArrowRight className="i" /></a></div>
          <QueryState query={inbox}>{page => {
            const items = page.items.filter(item => item.state === 'unassigned').slice(0, 6);
            return items.length ? <div className="list">{items.map(item => <a className="list-row" key={item.id} href={route(`/inbox/${item.id}`)}>
              <Inbox className="i text-3" /><div className="grow"><p className="list-title">{text(item, 'title')}</p><p className="list-desc">{date(item.created_at)} · 个人暂存</p></div><span className="badge">归项目</span><ArrowRight className="i" />
            </a>)}</div> : <Empty title="最近的资料已整理" detail="新录音、录屏和导入内容会先留在个人暂存。你可以先忙手头的事，稍后再归项目。" />;
          }}</QueryState>
        </section>
        <section className="stack"><div className="row"><h2 className="page-title">需要处理</h2><span className="grow" /><a className="btn btn-ghost" href={route('/notifications')}>查看全部</a></div>
          <QueryState query={notices}>{page => page.items.length ? <div className="list">{page.items.map(item => <a className="list-row" key={item.id} href={route('/notifications')}><CheckCircle2 className="i text-3" /><div className="grow"><p className="list-title">{text(item, 'text')}</p><p className="list-desc">{date(item.occurred_at)}</p></div></a>)}</div> : <Empty title="当前没有未读事项" detail="新的提交、确认和交付动态会出现在这里。" />}</QueryState>
        </section>
      </div>
      <section className="stack"><div className="row"><h2 className="form-section-title">我的项目</h2><span className="grow" /><a className="btn btn-ghost" href={route('/projects')}>全部项目</a></div>
        <QueryState query={projects}>{page => page.items.length ? <div className="home-projects">{page.items.map(item => <a className="list-row" key={item.id} href={route(`/projects/${item.id}`)}><FolderOpen className="i text-3" /><span className="grow">{text(item, 'name')}</span><Status value={item.status} /></a>)}</div> : <Empty title="还没有项目" detail="暂时没有项目也可以先采集和写资料。" />}</QueryState>
      </section>
    </div>
  </>;
}
export function Projects() {
  const { api, actor, desktop } = useRuntime();
  const management = useRoute(true).pathname.startsWith('/management');
  const [managementError, setManagementError] = useState<unknown>();
  const [open, setOpen] = useState(false);
  const orgs = useCollection(actor.is_admin && management ? "/v1/customer-orgs" : undefined);
  const options =
    orgs.data?.pages
      .flatMap((p) => p.items)
      .map((v) => ({ value: v.id, label: text(v, "name") })) || [];
  return (
    <>
      <Header
        title="项目"
        description="统一查看项目进度、需求与固定交付。"
        actions={
          actor.is_admin && (desktop ? <button className="btn" onClick={() => void workbenchNative('openCloud').catch(setManagementError)}>在云端管理新建项目</button> : !management ? <a className="btn" href="#/management/projects">在云端管理新建项目</a> : (
            <button className="btn btn-primary" onClick={() => setOpen(true)}>
              <Plus className="i" />
              新建项目
            </button>
          ))
        }
      />
      <ErrorNotice error={managementError || orgs.error} />
      <Collection
        path="/v1/projects"
        columns={[
          {
            label: "项目",
            render: (r) => (
              <div>
                <strong className="cell-main">{text(r, "name")}</strong>
                <p className="cell-sub">{text(r, "description")}</p>
              </div>
            ),
          },
          { label: "状态", render: (r) => <Status value={r.status} /> },
          { label: "更新时间", render: (r) => date(r.updated_at) },
        ]}
        onOpen={(r) => navigate(`/projects/${r.id}`)}
      />
      {open && (
        <Dialog title="新建项目" onClose={() => setOpen(false)}>
          {!options.length ? (
            <Empty
              title="先建立客户组织"
              detail="新项目需要关联客户组织。"
              action={
                <a className="btn btn-primary" href={route("/admin")}>
                  进入组织管理
                </a>
              }
            />
          ) : (
            <Form
              fields={[
                {
                  name: "customer_org_id",
                  label: "客户组织",
                  type: "select",
                  required: true,
                  options,
                },
                { name: "name", label: "项目名称", required: true },
                { name: "description", label: "项目说明", type: "textarea" },
              ]}
              label="新建项目"
              onCancel={() => setOpen(false)}
              onSave={async (body) => {
                const r = await api.write("/v1/projects", body);
                setOpen(false);
                navigate(`/projects/${r.id}`);
              }}
            />
          )}
          {orgs.hasNextPage && (
            <button className="btn" onClick={() => void orgs.fetchNextPage()}>
              加载更多客户
            </button>
          )}
        </Dialog>
      )}
    </>
  );
}
export function ProjectArea({
  projectID,
  tab,
  itemID,
}: {
  projectID: string;
  tab: string;
  itemID?: string;
}) {
  const { actor } = useRuntime();
  const q = useResource<Row>(`/v1/projects/${projectID}`);
  return (
    <QueryState query={q}>
      {(project) => {
        const own = actor.is_admin || text(project, "my_role") === "owner";
        const edit =
          actor.is_admin ||
          ["owner", "editor"].includes(text(project, "my_role"));
        const tabs = [
          ["overview", "概览"],
          ["submissions", "客户提交"],
          ["requirements", "需求"],
          ["tasks", "任务"],
          ["assets", "资料"],
          ["conversations", "讨论"],
          ["releases", "交付"],
          ["executions", "执行"],
          ["intelligence", "AI 审阅"],
          ["materials", "材料请求"],
          ["scope", "范围变更"],
          ...(own ? [["settings", "项目设置"]] : []),
        ];
        let content: React.ReactNode;
        if (tab === "overview")
          content = (
            <Overview project={project} canManage={own} canEdit={edit} />
          );
        else if (tab === "requirements")
          content = (
            <Requirements
              project={project}
              itemID={itemID}
              canEdit={edit}
              canManage={own}
            />
          );
        else if (tab === "tasks")
          content = <Tasks project={project} itemID={itemID} canEdit={edit} />;
        else if (tab === "submissions")
          content = (
            <Submissions project={project} itemID={itemID} canEdit={edit} />
          );
        else if (tab === "materials")
          content = <Materials project={project} canEdit={edit} />;
        else if (tab === "releases")
          content = (
            <Releases
              project={project}
              itemID={itemID}
              canEdit={edit}
              canManage={own}
            />
          );
        else if (tab === "scope")
          content = (
            <ScopeChanges project={project} canEdit={edit} canManage={own} />
          );
        else if (tab === "assets")
          content = <Assets project={project} canEdit={edit} canManage={own} />;
        else if (tab === "conversations")
          content = (
            <Conversations
              project={project}
              conversationID={itemID}
              canEdit={edit}
            />
          );
        else if (tab === "intelligence")
          content = (
            <Intelligence project={project} canEdit={edit} canManage={own} />
          );
        else if (tab === "executions")
          content = (
            <Executions project={project} canEdit={edit} canManage={own} />
          );
        else if (tab === "settings" && own)
          content = <ProjectSettings project={project} />;
        else content = <Empty title="这个页面暂不可访问" />;
        return (
          <>
            <Header
              title={text(project, "name")}
              description={text(project, "description")}
              back="/projects"
              actions={<Status value={project.status} />}
            />
            <nav className="tabs" aria-label="项目栏目">
              {tabs.map(([id, name]) => (
                <a
                  className="tab"
                  key={id}
                  href={route(`/projects/${projectID}/${id}`)}
                  aria-current={tab === id ? "page" : undefined}
                >
                  {name}
                </a>
              ))}
            </nav>
            <section
              key={`${projectID}/${tab}/${itemID || ""}`}
              className="stack"
            >
              {content}
            </section>
          </>
        );
      }}
    </QueryState>
  );
}
export function Overview({
  project,
  canManage,
  canEdit,
}: {
  project: Row;
  canManage: boolean;
  canEdit: boolean;
}) {
  const { api } = useRuntime();
  const [form, setForm] = useState<
    "project" | "milestone" | "publish" | Row | null
  >(null);
  const q = useCollection(`/v1/projects/${project.id}/milestones`);
  const ms = q.data?.pages.flatMap((p) => p.items) || [];
  const fields: Field[] =
    form === "project"
      ? [
          {
            name: "name",
            label: "项目名称",
            required: true,
            initial: project.name,
          },
          {
            name: "description",
            label: "项目说明",
            type: "textarea",
            initial: project.description,
          },
          {
            name: "status",
            label: "状态",
            type: "select",
            required: true,
            initial: project.status,
            options: ["active", "paused", "completed", "archived"].map((v) => ({
              value: v,
              label:
                {
                  active: "进行中",
                  paused: "暂停",
                  completed: "已完成",
                  archived: "归档",
                }[v] || v,
            })),
          },
        ]
      : form === "publish"
        ? [
            {
              name: "summary",
              label: "客户可见进度",
              type: "textarea",
              required: true,
            },
            {
              name: "milestone_ids",
              label: "包含的里程碑",
              type: "multiselect",
              options: ms.map((v) => ({
                value: v.id,
                label: text(v, "title"),
              })),
            },
          ]
        : [
            {
              name: "title",
              label: "里程碑名称",
              required: true,
              initial: typeof form === "object" ? form?.title : "",
            },
            {
              name: "description",
              label: "说明",
              type: "textarea",
              initial: typeof form === "object" ? form?.description : "",
            },
            { name: "due_at", label: "计划时间", type: "datetime-local", initial: typeof form === "object" && form?.due_at ? (()=>{const d=new Date(String(form.due_at));return new Date(d.getTime()-d.getTimezoneOffset()*60000).toISOString().slice(0,16);})() : "" },
            ...(typeof form === "object" && form
              ? [
                  {
                    name: "status",
                    label: "状态",
                    type: "select" as const,
                    initial: form.status,
                    options: [
                      { value: "planned", label: "计划中" },
                      { value: "in_progress", label: "进行中" },
                      { value: "completed", label: "已完成" },
                      { value: "cancelled", label: "已取消" },
                    ],
                  },
                ]
              : []),
          ];
  return (
    <>
      <Header
        title="项目概览"
        actions={
          <>
            {canEdit && (
              <button className="btn" onClick={() => setForm("project")}>
                编辑项目
              </button>
            )}
            {canManage && (
              <button
                className="btn btn-primary"
                onClick={() => setForm("publish")}
              >
                发布进度给客户
              </button>
            )}
          </>
        }
      />
      <Fields
        row={project}
        fields={[
          ["status", "当前状态"],
          ["revision", "修订号"],
        ]}
      />
      <div className="row">
        <h2 className="page-title">里程碑</h2>
        <span className="grow" />
        {canEdit && (
          <button className="btn" onClick={() => setForm("milestone")}>
            <Plus className="i" />
            新增里程碑
          </button>
        )}
      </div>
      <Collection
        path={`/v1/projects/${project.id}/milestones`}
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
          { label: "状态", render: (r) => <Status value={r.status} /> },
          { label: "计划时间", render: (r) => date(r.due_at) },
        ]}
        onOpen={canEdit ? (r) => setForm(r) : undefined}
      />
      {form && (
        <Dialog
          title={
            form === "project"
              ? "编辑项目"
              : form === "publish"
                ? "发布进度"
                : "里程碑"
          }
          onClose={() => setForm(null)}
        >
          <Form
            fields={fields}
            label={form === "publish" ? "发布给客户" : "保存修改"}
            onCancel={() => setForm(null)}
            onSave={async (body) => {
              if (body.due_at === "") body.due_at = null;
              if (form === "project")
                await api.write(`/v1/projects/${project.id}`, body, {
                  method: "PATCH",
                  revision: project.revision,
                });
              else if (form === "publish")
                await api.write(
                  `/v1/projects/${project.id}/publish-progress`,
                  body,
                  { revision: project.revision },
                );
              else if (typeof form === "object")
                await api.write(`/v1/milestones/${form.id}`, body, {
                  method: "PATCH",
                  revision: form.revision,
                });
              else
                await api.write(`/v1/projects/${project.id}/milestones`, body);
              setForm(null);
            }}
          />
        </Dialog>
      )}
    </>
  );
}

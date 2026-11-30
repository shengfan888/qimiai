import { useState } from "react";
import {
  object,
  rows,
  text,
  type Row,
} from "../../../packages/workbench/src/api";
import {
  navigate,
  useCollection,
  useRuntime,
} from "../../../packages/workbench/src/runtime";
import {
  Collection,
  Dialog,
  Form,
  Header,
  MutationButton,
  date,
} from "../../../packages/workbench/src/ui";
import { ConversationThread } from "../../../packages/workbench/src/conversation";

const kinds: Record<string, string> = {
  project_group: "项目讨论",
  temporary_group: "临时小组",
  private: "内部私聊",
  customer_group: "客户群组",
  customer_private: "客户私聊",
};
export function Conversations({
  project,
  conversationID,
  canEdit,
}: {
  project: Row;
  conversationID?: string;
  canEdit: boolean;
}) {
  const { api, actor } = useRuntime();
  const [create, setCreate] = useState(false);
  const [manage, setManage] = useState<Row>();
  const members = useCollection(
    `/v1/projects/${project.id}/member-options?purpose=conversation`,
  );
  const options =
    members.data?.pages
      .flatMap((p) => p.items)
      .filter((r) => r.id !== actor.id)
      .map((r) => ({
        value: r.id,
        label: `${text(r, "display_name")} · ${r.kind === "customer" ? "客户" : "内部"}`,
      })) || [];
  if (conversationID)
    return (
      <>
        <ConversationThread
          id={conversationID}
          projectID={project.id}
          sources={[
            {
              kind: "requirement_version",
              label: "需求",
              path: `/v1/projects/${project.id}/requirements`,
            },
            {
              kind: "task",
              label: "任务",
              path: `/v1/projects/${project.id}/tasks`,
            },
            {
              kind: "execution",
              label: "执行",
              path: `/v1/executions?project_id=${project.id}`,
            },
            {
              kind: "release",
              label: "交付",
              path: `/v1/projects/${project.id}/releases`,
            },
          ]}
          controls={(conversation) => (
            <>
              <MutationButton
                label="退出讨论"
                path={`/v1/conversations/${conversation.id}/members/${actor.id}`}
                body={{ active: false }}
                options={{ method: "PUT", revision: conversation.revision }}
                confirm="退出后不再能读取此会话的消息。"
                onDone={() => navigate(`/projects/${project.id}/conversations`)}
              />
              {(actor.is_admin || project.my_role === "owner") &&
                !["private", "customer_private"].includes(
                  text(conversation, "kind"),
                ) && (
                  <button
                    className="btn"
                    onClick={() => setManage(conversation)}
                  >
                    管理讨论成员
                  </button>
                )}
            </>
          )}
        />
        {manage && (
          <Dialog title="讨论成员" onClose={() => setManage(undefined)}>
            <div className="stack">
              <p className="hint">新成员的历史可见范围遵循讨论建立时的设置。</p>
              <Form
                fields={[
                  {
                    name: "principal_id",
                    label: "项目成员",
                    type: "select",
                    required: true,
                    options,
                  },
                  {
                    name: "active",
                    label: "加入讨论（取消勾选表示移除）",
                    type: "checkbox",
                    initial: true,
                  },
                ]}
                label="应用成员调整"
                onSave={async (b) => {
                  await api.write(
                    `/v1/conversations/${manage.id}/members/${b.principal_id}`,
                    { active: b.active },
                    { method: "PUT", revision: manage.revision },
                  );
                  setManage(undefined);
                }}
              />
              {members.hasNextPage && (
                <button
                  className="btn"
                  onClick={() => void members.fetchNextPage()}
                >
                  加载更多项目成员
                </button>
              )}
            </div>
          </Dialog>
        )}
      </>
    );
  return (
    <>
      <Header
        title="讨论"
        description="项目讨论、临时小组和私聊各自保留参与人与历史可见范围。"
        actions={
          <button className="btn btn-primary" onClick={() => setCreate(true)}>
            新建讨论
          </button>
        }
      />
      <Collection
        path={`/v1/projects/${project.id}/conversations`}
        columns={[
          { label: "讨论", render: (r) => text(r, "title") },
          {
            label: "类型",
            render: (r) => kinds[text(r, "kind")] || text(r, "kind"),
          },
          {
            label: "历史范围",
            render: (r) =>
              r.history_mode === "all" ? "加入后可见全部历史" : "从加入时开始",
          },
          { label: "建立时间", render: (r) => date(r.created_at) },
        ]}
        onOpen={(r) =>
          navigate(`/projects/${project.id}/conversations/${r.id}`)
        }
      />
      {create && (
        <Dialog title="新建讨论" onClose={() => setCreate(false)}>
          <Form
            fields={[
              { name: "title", label: "讨论名称", required: true },
              {
                name: "kind",
                label: "类型",
                type: "select",
                required: true,
                initial: "project_group",
                options: Object.entries(kinds).map(([value, label]) => ({
                  value,
                  label,
                })),
              },
              {
                name: "principal_ids",
                label: "其他参与人",
                type: "multiselect",
                options,
                hint: "私聊必须选择一位；客户私聊必须选择一位客户。你会自动加入。",
              },
              {
                name: "history_mode",
                label: "后续加入成员可见历史",
                type: "select",
                required: true,
                initial: "since_join",
                options: [
                  { value: "since_join", label: "仅加入后的内容" },
                  { value: "all", label: "全部历史" },
                ],
              },
            ]}
            label="建立讨论"
            onSave={async (b) => {
              const r = await api.write(
                `/v1/projects/${project.id}/conversations`,
                b,
              );
              setCreate(false);
              navigate(`/projects/${project.id}/conversations/${r.id}`);
            }}
          />
          {members.hasNextPage && (
            <button
              className="btn"
              onClick={() => void members.fetchNextPage()}
            >
              加载更多项目成员
            </button>
          )}
        </Dialog>
      )}
    </>
  );
}

import { useState } from "react";
import { object, text, type Row } from "../../../../packages/workbench/src/api";
import {
  useCollection,
  useResource,
  useRuntime,
} from "../../../../packages/workbench/src/runtime";
import {
  Collection,
  Dialog,
  Form,
  Header,
  QueryState,
  Status,
  date,
  labels,
} from "../../../../packages/workbench/src/ui";

export function ProjectSettings({ project }: { project: Row }) {
  const { api } = useRuntime();
  const [mode, setMode] = useState<
    "member" | "invite" | { kind: "member" | "contact"; row: Row }
  >();
  const [invitation, setInvitation] = useState<Row>();
  const members = useCollection(
    `/v1/projects/${project.id}/member-options?purpose=membership`,
  );
  const options = members.data?.pages.flatMap((p) => p.items) || [];
  const row = typeof mode === "object" ? mode.row : undefined;
  const principal = object(row?.principal);
  return (
    <>
      <Header
        title="项目成员与策略"
        description="客户只接收明确发布的内容；AI 使用范围由项目负责人设置。"
        actions={
          <>
            <button className="btn" onClick={() => setMode("member")}>
              添加成员
            </button>
            <button
              className="btn btn-primary"
              onClick={() => setMode("invite")}
            >
              邀请客户
            </button>
          </>
        }
      />
      <Collection
        path={`/v1/projects/${project.id}/members`}
        columns={[
          {
            label: "成员",
            render: (r) => text(object(r.principal), "display_name"),
          },
          {
            label: "身份",
            render: (r) => <Status value={object(r.principal).kind} />,
          },
          { label: "角色", render: (r) => <Status value={r.role} /> },
          { label: "状态", render: (r) => (r.active ? "有效" : "已停用") },
          {
            label: "操作",
            render: (r) => (
              <div className="row">
                <button
                  className="btn btn-sm"
                  onClick={() => setMode({ kind: "member", row: r })}
                >
                  修改权限
                </button>
                {object(r.principal).kind === "internal" &&
                  r.active === true && (
                    <button
                      className="btn btn-sm"
                      onClick={() => setMode({ kind: "contact", row: r })}
                    >
                      客户联络权限
                    </button>
                  )}
              </div>
            ),
          },
        ]}
      />
      <AIPolicy projectID={project.id} />
      <InvocationLedger projectID={project.id} />
      {mode && (
        <Dialog
          title={
            mode === "invite"
              ? "邀请客户加入项目"
              : typeof mode === "object" && mode.kind === "contact"
                ? "设置客户联络权限"
                : "设置项目成员"
          }
          onClose={() => setMode(undefined)}
        >
          {mode === "invite" ? (
            <Form
              fields={[
                {
                  name: "email",
                  label: "客户已验证邮箱",
                  type: "email",
                  required: true,
                },
                {
                  name: "role",
                  label: "客户角色",
                  type: "select",
                  required: true,
                  initial: "customer_submitter",
                  options: [
                    { value: "customer_submitter", label: "提交材料、讨论" },
                    {
                      value: "customer_confirmer",
                      label: "提交材料、确认需求与验收",
                    },
                  ],
                },
              ]}
              label="生成邀请"
              description="邀请不会自动发送。生成后由你将邀请码交给对应客户。"
              onSave={async (b) => {
                setInvitation(
                  await api.write("/v1/invitations", {
                    ...b,
                    project_id: project.id,
                  }),
                );
                setMode(undefined);
              }}
            />
          ) : typeof mode === "object" && mode.kind === "contact" ? (
            <Form
              fields={[
                {
                  name: "active",
                  label: "允许客户将此成员选为私聊联系人",
                  type: "checkbox",
                  initial: true,
                },
              ]}
              label="应用联络权限"
              description="这是本次要应用的设置，保存后会同步客户可见联系人。"
              onSave={async (b) => {
                await api.write(
                  `/v1/projects/${project.id}/customer-contacts/${row?.principal_id}`,
                  b,
                  { method: "PUT", revision: project.revision },
                );
                setMode(undefined);
              }}
            />
          ) : (
            <>
              <Form
                fields={[
                  ...(row
                    ? []
                    : [
                        {
                          name: "principal_id",
                          label: "现有身份",
                          type: "select" as const,
                          required: true,
                          options: options.map((r) => ({
                            value: r.id,
                            label: `${text(r, "display_name")} · ${text(r, "kind") === "customer" ? "客户" : "内部"}`,
                          })),
                        },
                      ]),
                  {
                    name: "role",
                    label: "项目角色",
                    type: "select",
                    required: true,
                    initial: row?.role || "editor",
                    options: (row
                      ? principal.kind === "customer"
                        ? ["customer_submitter", "customer_confirmer"]
                        : ["owner", "editor", "viewer"]
                      : [
                          "owner",
                          "editor",
                          "viewer",
                          "customer_submitter",
                          "customer_confirmer",
                        ]
                    ).map((v) => ({ value: v, label: labels[v] })),
                  },
                  {
                    name: "active",
                    label: "有效成员",
                    type: "checkbox",
                    initial: row?.active ?? true,
                  },
                ]}
                label="保存成员权限"
                onSave={async (b) => {
                  const id = row?.principal_id || b.principal_id;
                  delete b.principal_id;
                  await api.write(
                    `/v1/projects/${project.id}/members/${id}`,
                    b,
                    { method: "PUT", revision: project.revision },
                  );
                  setMode(undefined);
                }}
              />
              {members.hasNextPage && (
                <button
                  className="btn"
                  onClick={() => void members.fetchNextPage()}
                >
                  加载更多身份
                </button>
              )}
            </>
          )}
        </Dialog>
      )}
      {invitation && (
        <Dialog title="客户邀请已生成" onClose={() => setInvitation(undefined)}>
          <div className="stack">
            <p>
              请将邀请码交给对应客户，在客户门户的“接受邀请”中输入。尚未自动发送。
            </p>
            <textarea
              className="textarea mono"
              readOnly
              value={text(invitation, "code")}
              aria-label="邀请码"
            />
            <p className="hint">有效期至 {date(invitation.expires_at)}</p>
            <button className="btn" onClick={() => setInvitation(undefined)}>
              已记下，关闭
            </button>
          </div>
        </Dialog>
      )}
    </>
  );
}
function AIPolicy({ projectID }: { projectID: string }) {
  const { api } = useRuntime();
  const q = useResource<Row>(`/v1/projects/${projectID}/ai-policy`);
  return (
    <details>
      <summary>AI 使用策略</summary>
      <QueryState query={q}>
        {(p) => (
          <Form
            key={p.revision}
            label="保存项目 AI 策略"
            fields={[
              {
                name: "allowed_providers",
                label: "允许的供应商标识",
                type: "textarea",
                initial: ((p.allowed_providers as string[]) || []).join("\n"),
                hint: "每行一个，与服务端已批准配置中的标识一致。留空将不允许外部调用。",
              },
              {
                name: "allowed_regions",
                label: "允许的数据地域",
                type: "textarea",
                initial: ((p.allowed_regions as string[]) || []).join("\n"),
                hint: "每行一个地域标识。",
              },
              {
                name: "allow_customer_data",
                label: "允许向获准模型提供客户数据",
                type: "checkbox",
                initial: p.allow_customer_data,
              },
              {
                name: "allow_cloud_code",
                label: "允许云端代码执行器",
                type: "checkbox",
                initial: p.allow_cloud_code,
              },
              {
                name: "allowed_agents",
                label: "获准代码执行器",
                type: "multiselect",
                initial: p.allowed_agents,
                options: [
                  { value: "codex", label: "Codex" },
                  { value: "claude", label: "Claude" },
                ],
              },
              {
                name: "retention_days",
                label: "模型数据保留天数上限",
                type: "number",
                required: true,
                initial: p.retention_days,
                min: 1,
                max: 3650,
              },
              {
                name: "daily_invocation_limit",
                label: "每日调用次数上限",
                type: "number",
                required: true,
                initial: p.daily_invocation_limit,
                min: 0,
                max: 100000,
              },
            ]}
            onSave={async (b) => {
              for (const k of ["allowed_providers", "allowed_regions"])
                b[k] = String(b[k])
                  .split(/[\n,，]/)
                  .map((v) => v.trim())
                  .filter(Boolean);
              await api.write(`/v1/projects/${projectID}/ai-policy`, b, {
                method: "PUT",
                revision: p.revision,
              });
            }}
          />
        )}
      </QueryState>
    </details>
  );
}
function InvocationLedger({ projectID }: { projectID: string }) {
  const { api } = useRuntime();
  const [selected, setSelected] = useState<Row>();
  return (
    <details>
      <summary>模型调用与人工对账</summary>
      <Collection
        path={`/v1/projects/${projectID}/model-invocations`}
        columns={[
          {
            label: "调用",
            render: (r) =>
              `${text(r, "provider")} / ${text(r, "model")} · ${text(r, "purpose")}`,
          },
          { label: "状态", render: (r) => <Status value={r.state} /> },
          { label: "时间", render: (r) => date(r.created_at) },
          {
            label: "对账",
            render: (r) =>
              r.state === "unknown" ||
              (r.state === "sent" &&
                Date.now() - new Date(text(r, "created_at")).getTime() >
                  3600000) ? (
                <button className="btn btn-sm" onClick={() => setSelected(r)}>
                  记录人工对账
                </button>
              ) : (
                "—"
              ),
          },
        ]}
      />
      {selected && (
        <Dialog
          title="记录供应商侧对账结果"
          onClose={() => setSelected(undefined)}
        >
          <Form
            description="对账依据来自供应商；即使确认未执行，也不会自动重发原请求。"
            fields={[
              {
                name: "outcome",
                label: "确认结果",
                type: "select",
                required: true,
                options: [
                  { value: "completed", label: "供应商已完成" },
                  { value: "not_executed", label: "供应商确认未执行" },
                ],
              },
              {
                name: "provider_reference",
                label: "供应商记录编号或查询依据",
                required: true,
                maxLength: 200,
              },
            ]}
            label="记录对账"
            onSave={async (b) => {
              await api.write(
                `/v1/model-invocations/${selected.id}/reconcile`,
                b,
                { revision: selected.revision },
              );
              setSelected(undefined);
            }}
          />
        </Dialog>
      )}
    </details>
  );
}

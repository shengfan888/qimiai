import { useState } from "react";
import { Plus } from "lucide-react";
import { BatchUploadPanel, EvidenceViewer, UploadPanel } from "../../../../packages/viewers/src";
import {
  object,
  rows,
  text,
  type Row,
  type Page,
} from "../../../../packages/workbench/src/api";
import {
  useResource,
  useRuntime,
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
  size,
  type Field,
} from "../../../../packages/workbench/src/ui";

export function Assets({
  project,
  canEdit,
  canManage,
}: {
  project: Row;
  canEdit: boolean;
  canManage: boolean;
}) {
  const [upload, setUpload] = useState(false);
  const [selected, setSelected] = useState<string>();
  const [preview, setPreview] = useState<Row>();
  return (
    <>
      <Header
        title="项目资料"
        description="每次上传产生独立版本。任务、讨论和交付引用固定版本。"
        actions={
          canEdit && (
            <button className="btn btn-primary" onClick={() => setUpload(true)}>
              <Plus className="i" />
              上传文件
            </button>
          )
        }
      />
      <Collection
        path={`/v1/projects/${project.id}/assets`}
        columns={[
          {
            label: "文件",
            render: (r) => (
              <button className="btn btn-ghost" onClick={() => setPreview(r)}>
                {text(r, "path", text(r, "filename"))}
              </button>
            ),
          },
          { label: "状态", render: (r) => <Status value={r.status} /> },
          { label: "更新时间", render: (r) => date(r.updated_at) },
          { label: "到期时间", render: (r) => date(r.expires_at) },
        ]}
        onOpen={(r) => setSelected(r.id)}
      />
      {upload && (
        <Dialog title="上传项目资料" onClose={() => setUpload(false)}>
          <BatchUploadPanel
            projectID={project.id}
            onUploaded={() => {}}
            onClose={() => setUpload(false)}
          />
        </Dialog>
      )}
      {selected && (
        <Dialog
          title="资料版本与预览"
          wide
          onClose={() => setSelected(undefined)}
        >
          <AssetDetail
            id={selected}
            canEdit={canEdit}
            canManage={canManage}
            onDeleted={() => setSelected(undefined)}
          />
        </Dialog>
      )}
      {preview && (
        <Dialog
          title={text(preview, "path")}
          wide
          onClose={() => setPreview(undefined)}
        >
          <EvidenceViewer
            versionID={text(preview, "current_version_id")}
            filename={text(preview, "filename", text(preview, "path"))}
          />
        </Dialog>
      )}
    </>
  );
}
function AssetDetail({
  id,
  canEdit,
  canManage,
  onDeleted,
}: {
  id: string;
  canEdit: boolean;
  canManage: boolean;
  onDeleted: () => void;
}) {
  const { api } = useRuntime();
  const q = useResource<Row>(`/v1/assets/${id}`);
  const [mode, setMode] = useState<"upload" | "rename" | "retention">();
  const [version, setVersion] = useState<Row>();
  return (
    <QueryState query={q}>
      {(asset) => (
        <div className="stack">
          <h2>{text(asset, "path")}</h2>
          <div className="row">
            {canEdit && (
              <>
                <button className="btn" onClick={() => setMode("upload")}>
                  上传新版本
                </button>
                <button className="btn" onClick={() => setMode("rename")}>
                  重命名
                </button>
                <MutationButton
                  label="删除资料"
                  path={`/v1/assets/${id}`}
                  options={{ method: "DELETE", revision: asset.revision }}
                  confirm="删除后所有版本与派生内容将停止提供；保留策略允许时再清除原件。此操作不能用版本恢复撤销。"
                  onDone={onDeleted}
                />
              </>
            )}
            {canManage && (
              <button className="btn" onClick={() => setMode("retention")}>
                保留策略
              </button>
            )}
          </div>
          <Collection
            path={`/v1/assets/${id}/versions`}
            columns={[
              {
                label: "版本",
                render: (r) => (
                  <span className="mono">
                    {r.id.slice(-8)}{" "}
                    {r.id === asset.current_version_id ? "· 当前" : ""}
                  </span>
                ),
              },
              { label: "大小", render: (r) => size(r.size) },
              {
                label: "SHA-256",
                render: (r) => (
                  <span className="mono">
                    {text(r, "sha256").slice(0, 16)}…
                  </span>
                ),
              },
              { label: "上传时间", render: (r) => date(r.created_at) },
              {
                label: "恢复",
                render: (r) =>
                  canEdit && r.id !== asset.current_version_id ? (
                    <MutationButton
                      label="恢复为新版本"
                      path={`/v1/assets/${id}/restore`}
                      body={{ version_id: r.id }}
                      options={{ revision: asset.revision }}
                      confirm="历史版本会复制为新的当前版本，后续修改继续保留。"
                    />
                  ) : (
                    "—"
                  ),
              },
            ]}
            onOpen={setVersion}
          />
          {mode && (
            <Dialog
              title={
                mode === "upload"
                  ? "上传新版本"
                  : mode === "rename"
                    ? "重命名资料"
                    : "设置保留策略"
              }
              onClose={() => setMode(undefined)}
            >
              {mode === "upload" ? (
                <UploadPanel
                  projectID={text(asset, "project_id")}
                  asset={{
                    id: asset.id,
                    current_version_id: text(asset, "current_version_id"),
                    revision: asset.revision!,
                    path: text(asset, "path"),
                  }}
                  onUploaded={() => setMode(undefined)}
                  onClose={() => setMode(undefined)}
                />
              ) : (
                <Form
                  fields={
                    mode === "rename"
                      ? [
                          {
                            name: "path",
                            label: "项目内路径",
                            initial: asset.path,
                            required: true,
                            maxLength: 1024,
                          },
                        ]
                      : [
                          {
                            name: "expires_at",
                            label: "到期时间",
                            type: "datetime-local",
                            hint: "留空表示不设置到期时间。",
                            initial: localDate(asset.expires_at),
                          },
                          {
                            name: "retain_until",
                            label: "合同保留至",
                            type: "datetime-local",
                            initial: localDate(asset.retain_until),
                          },
                          {
                            name: "reason",
                            label: "调整理由",
                            type: "textarea",
                            required: true,
                            maxLength: 1000,
                          },
                        ]
                  }
                  label="保存修改"
                  onSave={async (b) => {
                    if (mode === "retention") {
                      b.expires_at = b.expires_at || null;
                      b.retain_until = b.retain_until || null;
                    }
                    await api.write(
                      `/v1/assets/${id}${mode === "retention" ? "/retention" : ""}`,
                      b,
                      {
                        method: mode === "retention" ? "PUT" : "PATCH",
                        revision: asset.revision,
                      },
                    );
                    setMode(undefined);
                  }}
                />
              )}
            </Dialog>
          )}
          {version && (
            <Dialog
              title={text(version, "filename", "固定版本")}
              wide
              onClose={() => setVersion(undefined)}
            >
              <div className="stack">
                <EvidenceViewer
                  versionID={version.id}
                  filename={text(version, "filename")}
                  mediaType={text(version, "media_type")}
                />
                <Processing
                  version={version}
                  projectID={text(asset, "project_id")}
                  canEdit={canEdit}
                />
              </div>
            </Dialog>
          )}
        </div>
      )}
    </QueryState>
  );
}
export function localDate(value: unknown) {
  if (typeof value !== "string") return "";
  const d = new Date(value);
  return Number.isNaN(d.getTime())
    ? ""
    : new Date(d.getTime() - d.getTimezoneOffset() * 60000)
        .toISOString()
        .slice(0, 16);
}
export function ModelFields({
  projectID,
  purpose = false,
  onSubmit,
}: {
  projectID: string;
  purpose?: boolean;
  onSubmit: (body: Record<string, unknown>) => Promise<unknown>;
}) {
  const q = useResource<Row>(`/v1/projects/${projectID}/ai-policy`);
  return (
    <QueryState query={q}>
      {(policy) => (
        <Form
          description="请求将受当前项目 AI 策略与服务端已配置供应商限制；外部调用失败或未知时不会自动重复。"
          fields={[
            ...(purpose
              ? [
                  {
                    name: "purpose",
                    label: "处理任务",
                    type: "select" as const,
                    required: true,
                    options: [
                      { value: "ocr", label: "文字识别 OCR" },
                      { value: "asr", label: "语音转写 ASR" },
                      { value: "classification", label: "分类候选" },
                      { value: "summary", label: "摘要候选" },
                    ],
                  },
                ]
              : []),
            {
              name: "provider",
              label: "获准供应商",
              type: "select",
              required: true,
              options: ((policy.allowed_providers as string[]) || []).map(
                (v) => ({ value: v, label: v }),
              ),
            },
            {
              name: "model",
              label: "模型标识",
              required: true,
              maxLength: 200,
            },
          ]}
          label="发起处理"
          onSave={onSubmit}
        />
      )}
    </QueryState>
  );
}
function Processing({
  version,
  projectID,
  canEdit,
}: {
  version: Row;
  projectID: string;
  canEdit: boolean;
}) {
  const { api } = useRuntime();
  const q = useResource<Page & { selected_result_id: string | null }>(
    `/v1/assets/versions/${version.id}/processing-results`,
  );
  const [mode, setMode] = useState<
    "model" | { kind: "correct" | "adopt"; row: Row }
  >();
  return (
    <section className="stack">
      <div className="row">
        <h3 className="grow">处理与证据采用</h3>
        {canEdit && (
          <>
            <MutationButton
              label="重新解析"
              path={`/v1/assets/versions/${version.id}/parse`}
            />
            <button
              className="btn"
              disabled={!projectID}
              onClick={() => setMode("model")}
            >
              OCR / 转写 / 摘要
            </button>
          </>
        )}
      </div>
      <QueryState query={q}>
        {(page) => (
          <>
            <Table
              items={page.items}
              columns={[
                {
                  label: "处理结果",
                  render: (r) => (
                    <div>
                      {text(r, "kind")}{" "}
                      {r.id === page.selected_result_id && (
                        <span className="badge badge-ok">当前采用</span>
                      )}
                      <p className="text-3">
                        {text(r, "provider")}{" "}
                        {text(r, "model", text(r, "processor_version"))}
                      </p>
                      {r.is_fixture === true && (
                        <span className="badge badge-warn">测试结果</span>
                      )}
                    </div>
                  ),
                },
                { label: "状态", render: (r) => <Status value={r.status} /> },
                { label: "时间", render: (r) => date(r.created_at) },
                {
                  label: "操作",
                  render: (r) =>
                    canEdit &&
                    ["parse", "ocr", "asr", "correction"].includes(
                      text(r, "kind"),
                    ) &&
                    ["candidate", "succeeded"].includes(text(r, "status")) ? (
                      <div className="row">
                        <button
                          className="btn btn-sm"
                          onClick={() => setMode({ kind: "correct", row: r })}
                        >
                          校正文字
                        </button>
                        <button
                          className="btn btn-sm"
                          onClick={() => setMode({ kind: "adopt", row: r })}
                        >
                          采用证据
                        </button>
                      </div>
                    ) : null,
                },
              ]}
            />
            {page.items.map((r) => (
              <details key={r.id}>
                <summary>{text(r, "kind")} 内容与定位</summary>
                <div className="stack">
                  {rows(r.spans).map((span, i) => (
                    <div key={i}>
                      <small className="mono text-3">
                        {JSON.stringify(span.location)}
                      </small>
                      <Markdown>{text(span, "text")}</Markdown>
                    </div>
                  ))}
                  {!rows(r.spans).length && (
                    <pre data-code>{JSON.stringify(r.output, null, 2)}</pre>
                  )}
                  {rows(r.warnings).map((w, i) => (
                    <p className="text-3" key={i}>
                      {text(w, "code")} {text(w, "detail")}
                    </p>
                  ))}
                </div>
              </details>
            ))}
          </>
        )}
      </QueryState>
      {mode && (
        <Dialog
          title={
            mode === "model"
              ? "请求模型处理"
              : mode.kind === "correct"
                ? "校正文字，保留原定位"
                : "采用此份证据"
          }
          wide
          onClose={() => setMode(undefined)}
        >
          {mode === "model" ? (
            <ModelFields
              projectID={projectID}
              purpose
              onSubmit={async (b) => {
                await api.write(
                  `/v1/assets/versions/${version.id}/model-jobs`,
                  { ...b, project_id: projectID },
                );
                setMode(undefined);
              }}
            />
          ) : mode.kind === "adopt" ? (
            <Form
              fields={[
                {
                  name: "note",
                  label: "采用理由",
                  type: "textarea",
                  required: true,
                  maxLength: 2000,
                },
              ]}
              label="采用证据并更新检索"
              onSave={async (b) => {
                await api.write(
                  `/v1/ingestion/results/${mode.row.id}/adopt`,
                  b,
                  { revision: mode.row.revision },
                );
                setMode(undefined);
              }}
            />
          ) : (
            <Form
              fields={[
                ...rows(mode.row.spans).map((s, i) => ({
                  name: `span_${i}`,
                  label: `文字片段 ${i + 1}`,
                  type: "textarea" as const,
                  initial: s.text,
                  required: true,
                  maxLength: 100000,
                  hint: JSON.stringify(s.location),
                })),
                {
                  name: "note",
                  label: "校正说明",
                  type: "textarea",
                  required: true,
                  maxLength: 2000,
                },
              ]}
              label="保存校正候选"
              onSave={async (b) => {
                await api.write(
                  `/v1/ingestion/results/${mode.row.id}/corrections`,
                  {
                    note: b.note,
                    spans: rows(mode.row.spans).map((s, i) => ({
                      text: b[`span_${i}`],
                      location: s.location,
                    })),
                  },
                );
                setMode(undefined);
              }}
            />
          )}
        </Dialog>
      )}
    </section>
  );
}

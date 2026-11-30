import { useState } from "react";
import { FileText, Plus, X } from "lucide-react";
import { EvidenceViewer, UploadPanel } from "../../viewers/src";
import { text, type Row } from "./api";
import { useRuntime } from "./runtime";
import { Dialog, SelectFrom, size } from "./ui";

export function FixedFiles({
  ids,
  files,
  anchor,
  receiptOnly = false,
}: {
  ids?: unknown;
  files?: Row[];
  anchor?: Record<string, unknown>;
  receiptOnly?: boolean;
}) {
  const [selected, setSelected] = useState<Row>();
  const versions =
    files ||
    (Array.isArray(ids)
      ? ids.filter((v) => typeof v === "string").map((id) => ({ id }) as Row)
      : []);
  if (receiptOnly)
    return (
      <div className="stack">
        <div className="list">
          {versions.map((f) => (
            <div className="list-row" key={f.id}>
              <FileText className="i" />
              <span className="grow">附件已收存</span>
              <code>{f.id}</code>
            </div>
          ))}
        </div>
        {versions.length > 0 && (
          <p className="hint">
            这些是本次上传的固定版本回执。项目整理并发布交付后，可从交付清单查看原件。
          </p>
        )}
      </div>
    );
  return (
    <>
      <div className="list">
        {versions.map((f) => (
          <button
            className="list-row"
            key={f.id}
            onClick={() => setSelected(f)}
          >
            <FileText className="i" />
            <span className="grow">
              {text(f, "filename", `固定附件 · ${f.id.slice(-8)}`)}
            </span>
            {f.size !== undefined && (
              <span className="text-3">{size(f.size)}</span>
            )}
            <span className="badge">查看原件</span>
          </button>
        ))}
      </div>
      {selected && (
        <Dialog
          title={text(selected, "filename", "固定版本附件")}
          wide
          onClose={() => setSelected(undefined)}
        >
          <EvidenceViewer
            versionID={selected.id}
            filename={text(selected, "filename") || undefined}
            mediaType={text(selected, "media_type") || undefined}
            anchor={anchor}
            onClose={() => setSelected(undefined)}
          />
        </Dialog>
      )}
    </>
  );
}

export function Attachments({
  projectID,
  value,
  onChange,
  allowExisting = true,
}: {
  projectID?: string;
  value: Row[];
  onChange: (value: Row[]) => void;
  allowExisting?: boolean;
}) {
  const { surface } = useRuntime();
  const [mode, setMode] = useState<"upload" | "existing">();
  return (
    <section className="stack">
      <div className="row">
        <strong>固定版本附件</strong>
        <span className="grow" />
        {allowExisting && surface === "internal" && projectID && (
          <button className="btn btn-sm" onClick={() => setMode("existing")}>
            选择项目资料
          </button>
        )}
        <button className="btn btn-sm" onClick={() => setMode("upload")}>
          <Plus className="i" />
          上传文件
        </button>
      </div>
      {value.map((v) => (
        <div className="row" key={v.id}>
          <FileText className="i" />
          <span className="grow">{text(v, "filename", v.id)}</span>
          <button
            className="btn btn-ghost btn-icon"
            aria-label="移除附件"
            onClick={() => onChange(value.filter((i) => i.id !== v.id))}
          >
            <X className="i" />
          </button>
        </div>
      ))}
      {mode && (
        <Dialog
          title={mode === "upload" ? "上传附件" : "选择项目资料"}
          onClose={() => setMode(undefined)}
        >
          {mode === "upload" ? (
            <UploadPanel
              projectID={projectID}
              onUploaded={(v) => {
                onChange([...value.filter((i) => i.id !== v.id), v]);
                setMode(undefined);
              }}
              onClose={() => setMode(undefined)}
            />
          ) : (
            <SelectFrom
              path={`/v1/projects/${projectID}/assets`}
              multiple
              onSelect={(items) => {
                const incoming = items
                  .filter((a) => text(a, "current_version_id"))
                  .map((a) => ({
                    id: text(a, "current_version_id"),
                    filename: text(a, "path"),
                    asset_id: a.id,
                  }));
                onChange([
                  ...value.filter((v) => !incoming.some((i) => i.id === v.id)),
                  ...incoming,
                ]);
                setMode(undefined);
              }}
            />
          )}
        </Dialog>
      )}
    </section>
  );
}

export function EvidenceLinks({ value }: { value: unknown }) {
  const refs = Array.isArray(value) ? (value as Record<string, unknown>[]) : [];
  return (
    <div className="stack">
      {refs.map((r, i) => {
        const id = text(
          r,
          "asset_version_id",
          text(r, "version_id", text(r, "object_id")),
        );
        return id ? (
          <FixedFiles key={`${id}-${i}`} ids={[id]} anchor={r} />
        ) : (
          <p className="text-3" key={i}>
            证据定位：{JSON.stringify(r)}
          </p>
        );
      })}
    </div>
  );
}

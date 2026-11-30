import { object, text } from "./api";
import { date, Markdown } from "./ui";

export function AcceptanceDetails({ value }: { value: unknown }) {
  const record = object(value);
  if (!record.id) return null;
  return (
    <section className="card stack">
      <h3>
        {record.decision === "accept" ? "客户已通过验收" : "客户已退回交付"}
      </h3>
      <p className="text-2">
        {date(record.created_at)} · 确认人{" "}
        {text(record, "principal_id").slice(-8)}
      </p>
      {text(record, "comment") ? (
        <Markdown>{text(record, "comment")}</Markdown>
      ) : (
        <p className="text-3">未填写备注。</p>
      )}
      <p className="hint">该决定绑定本次固定清单，后续调整以新的交付继续。</p>
    </section>
  );
}

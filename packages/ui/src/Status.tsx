import { labels } from "./format";

const OK = ["completed", "confirmed", "accepted", "succeeded", "ready"];
const DANGER = ["blocked", "failed", "rejected", "dead"];
const WARN = ["pending_confirmation", "waiting_for_person", "review_required", "unknown"];

export function Status({ value }: { value: unknown }) {
  const v = typeof value === "string" ? value : "";
  return (
    <span
      className={`badge ${OK.includes(v) ? "badge-ok" : DANGER.includes(v) ? "badge-danger" : WARN.includes(v) ? "badge-warn" : ""}`}
    >
      {labels[v] || v || "—"}
    </span>
  );
}

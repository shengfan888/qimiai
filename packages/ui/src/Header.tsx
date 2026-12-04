import type { ReactNode } from "react";
import { ArrowLeft } from "lucide-react";

/** 页头。返回链接由调用方给出完整地址（路由规则在 workbench，不在这里）。 */
export function Header({
  title,
  description,
  actions,
  backHref,
}: {
  title: string;
  description?: string;
  actions?: ReactNode;
  backHref?: string;
}) {
  return (
    <header className="page-head">
      <div>
        {backHref && (
          <a className="btn btn-ghost btn-sm" href={backHref}>
            <ArrowLeft className="i" />
            返回
          </a>
        )}
        <h1 className="page-title">{title}</h1>
        {description && <p className="page-desc">{description}</p>}
      </div>
      <div className="row">{actions}</div>
    </header>
  );
}

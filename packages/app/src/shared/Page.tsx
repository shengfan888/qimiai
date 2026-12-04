import { useEffect, type ReactNode } from 'react';

/** 一个页面的骨架：对象头部（位置 ＋ 操作）在上，内容在可滚动的纸面里。检查器在 F1 加。 */
export function Page({
  title,
  actions,
  children,
}: {
  title: string;
  actions?: ReactNode;
  children: ReactNode;
}) {
  useEffect(() => { document.title = `${title} · FDE 工作台`; }, [title]);
  return (
    <section className="view">
      <div className="view-main">
        <header className="topbar">
          <nav className="crumbs" aria-label="位置">
            <span aria-current="page">{title}</span>
          </nav>
          <span className="grow" />
          {actions}
        </header>
        <div className="sheet-main">
          <div className="page page-narrow">
            <h1 className="sr-only">{title}</h1>
            {children}
          </div>
        </div>
      </div>
    </section>
  );
}

// 旧界面（石墨 ＋ lively.css）。过渡期只修缺陷，F6 删除。
import React from "react";
import { createRoot } from "react-dom/client";
import { Application } from "../../../packages/workbench/src/runtime";
import "../../../packages/ui/styles/workbench.css";
import { InternalApp } from "./App";

export function start(element: HTMLElement) {
  createRoot(element).render(
    <React.StrictMode>
      <Application surface="internal">
        <InternalApp />
      </Application>
    </React.StrictMode>,
  );
}

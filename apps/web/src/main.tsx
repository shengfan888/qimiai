import React from "react";
import { createRoot } from "react-dom/client";
import { Application } from "../../../packages/workbench/src/runtime";
import "../../../packages/ui/styles/workbench.css";
import { InternalApp } from "./App";
createRoot(document.getElementById("root")!).render(
  <React.StrictMode>
    <Application surface="internal">
      <InternalApp />
    </Application>
  </React.StrictMode>,
);

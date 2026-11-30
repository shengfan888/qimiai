import React from "react";
import ReactDOM from "react-dom/client";
import { Application } from "../../../packages/workbench/src/runtime";
import "../../../packages/ui/styles/workbench.css";
import { PortalApp } from "./App";
ReactDOM.createRoot(document.getElementById("root")!).render(
  <React.StrictMode>
    <Application surface="portal">
      <PortalApp />
    </Application>
  </React.StrictMode>,
);

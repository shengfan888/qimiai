import { readShellChoice } from "../../../packages/app/src/appearance";
import { isManagementMirror } from "../../../packages/workbench/src/runtime";

/**
 * 按"使用新界面"只载入一套界面和它的样式（两套样式不能同时存在）。
 * 云端管理（Mac 打开的管理窗口、/management、/admin）在 F6 之前一直用旧界面。
 */
async function start(element: HTMLElement) {
  const management = isManagementMirror() || /^#\/(management|admin)(\/|\?|$)/.test(window.location.hash);
  if (!management && (await readShellChoice()) === "atelier") return (await import("./atelier")).start(element);
  (await import("./legacy")).start(element);
}

void start(document.getElementById("root")!);

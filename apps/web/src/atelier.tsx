// 新界面（工坊）：壳和功能都在 packages/app，这里只套上组织账号登录和云端请求。
import { mount } from "../../../packages/app/src/mount";
import { webPlatform } from "../../../packages/app/src/platform/web";
import { Application } from "../../../packages/workbench/src/runtime";

export function start(element: HTMLElement) {
  return mount(element, webPlatform, (app) => <Application surface="internal">{app}</Application>);
}

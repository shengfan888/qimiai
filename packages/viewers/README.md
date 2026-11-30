# 文件上传与证据浏览

在 `Application` / `useRuntime` 登录上下文中使用，从 `packages/viewers/src/index.ts` 导入。复用全局 `packages/ui/styles`，组件不注入全局样式。

```tsx
import { BatchUploadPanel, UploadPanel, EvidenceViewer, type AssetVersion } from '../../../packages/viewers/src';

<BatchUploadPanel
  projectID={project.id}
  onUploaded={async (version: AssetVersion) => { await registerIfNeeded(version); refreshFiles(); }}
  onClose={closeUpload}
/>

<UploadPanel
  projectID={project.id}
  onUploaded={(version: AssetVersion) => { refreshFiles(); closeUpload(); }}
  onClose={closeUpload}
/>

<EvidenceViewer
  versionID={attachment.version_id}
  filename={attachment.filename}
  mediaType={attachment.media_type}
  anchor={attachment.locator}
  onClose={closePreview}
/>
```

上传现有资产版本时传入 `asset: { id, current_version_id, revision, path }`。已有操作始终保留原基础版本及修订号，父组件刷新资料不会自动重置条件。内部项目上传面向项目成员；无项目上传保持私有；门户上传使用私有受众，后续显式资料提交由业务页面完成共享。

批量入口使用 `BatchUploadPanel({ projectID?, onUploaded, onClose? })`，单附件及已有资产的新版本继续使用 `UploadPanel`。批量回调逐文件调用并等待 `void | Promise<void>`，父级不要在第一份文件完成时关闭面板。收件箱等登记操作应使用 `version.id` 派生的稳定幂等键：登记失败时条目保留为可重试，先向服务端确认原上传版本再重试登记，不创建替代版本。

## 上传合同

- 所有 API 写入使用公共 CSRF / 幂等层。分片大小和数量以服务端为准，分片直接 PUT，浏览器自动设置 Blob 的 Content-Length；存储必须允许前端 origin PUT 并 expose ETag。
- SHA-256 在本地 Worker 中按 4 MiB 增量计算。刷新后重新选择文件并匹配哈希才能继续。IndexedDB 只保存文件名、大小、哈希、原请求与幂等键、会话标识、ETag 和到期时间，按 API origin、账号、surface、项目及目标资产隔离；不保存文件内容、登录凭证或预签名 URL。
- 暂停中止当前网络/Worker，不发送服务器删除或中止请求，不新建替代版本。已抵达服务器的请求可能继续完成；再次继续时查询原会话，并沿用原 complete / commit 幂等键。提交冲突不自动改基线。
- 服务端验证轮询最多持续 2 分钟；仍未完成时保留操作，由用户继续查询。元数据按上传会话期限失效。浏览器存储不可用时暂停，不降级为无法恢复的上传。
- 批量可多选或拖放文件，先逐个校验并持久化必要元数据；明确点击开始后，按文件顺序完成传输、校验、提交和父级登记。单项失败不阻止后续项，重试由用户发起。关闭或暂停停止当前本地任务；已持久化的操作可重选同一哈希文件继续，尚未校验的文件需重新选择。移出队列不会删除服务端原件或中止原会话。
- 批量重选同文件名、大小及哈希时也识别仍在有效期内的完成回执，继续时复验原会话与原 commit 幂等键；同一队列内的重复选择合并，不因为关闭面板或父级登记失败而重新创建上传。

## 浏览合同

- 只访问 `api.path('/assets/versions/{id}/download')`，预览加 `?inline=true`。不接受外部 URL。音视频使用带 cookie 的受控 Range 流，定位参数为 `start_ms` / `end_ms`；点击“播放引用片段”在结束点暂停。浏览器不支持的编码明确报错。
- PDF 阅读器经 React.lazy / Suspense 在实际预览 PDF 时加载，通过 PDF.js 在本地 Worker 解析，以 canvas 逐页显示。PDF Worker、CMap、标准字体和允许的解码 WASM 随 Vite 打包，不依赖 CDN；不挂载脚本、XFA、表单、注释链接或附件。可通过 `page` 定位。
- PNG、JPEG、GIF、WebP 按文件签名识别，使用可释放的 Blob URL。HTML、SVG、宏不执行。PDF/位图浏览器下载上限 128 MiB，纯文本 8 MiB；较大原件保留原件下载入口。
- 内部读取 `/processing-results` 的真实 spans 与 `selected_result_id`，支持页、段落、工作表/单元格、幻灯片和媒体时间定位。可选历史处理版本，候选及 fixture 标记保留。结果与 spans 分页展示。门户不请求内部处理结果。
- Office 没有固定版渲染时，明确展示实际提取内容及原件下载，不生成假 PDF。纯文本用 React 文本节点显示。
- 来源权限通过资源查询失效事件和窗口重新聚焦复验；身份世代变化、退出或来源 401/403/404/410 时关闭内容，取消请求、销毁 PDF Worker、停止媒体流并释放 Blob URL。已经由用户下载的文件不受浏览器清理控制。

## 验证

- 独立 TypeScript：`npx tsc --noEmit -p packages/viewers/tsconfig.json`。
- Vite ES library 构建已验证 Worker 和本地 PDF 资源打包。
- frontend-taste 静态检查已通过。
- `tests/browser/upload-preview.spec.ts` 提供真实服务场景：分片暂停/刷新恢复、批量串行及失败原会话重试、文本安全呈现、身份世代变化释放位图 URL。由 Owner 配置 `FDE_E2E_PROJECT_URL`（已登录、提供批量上传入口的项目资料页面）及可选 `FDE_E2E_STORAGE_STATE`，统一串行执行；组件实现者没有启动共享服务或执行这些场景。测试文件需根提供 `@types/node`。

浏览器实测、真实存储 CORS、权限并发撤销、PDF/媒体格式兼容矩阵仍以集成测试和目标浏览器验收为准。

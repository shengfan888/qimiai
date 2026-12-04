# 接口合同（前后端唯一的约定）

> 前端（Claude）只按本文和生成的类型写代码；后端（GPT）保证实现与本文一致。改合同：先改本文和合同文件，再改实现，并在文末"变更记录"写一行。
> 本文的类型用 TypeScript 写，方便两边阅读；**机器可读的权威版本**是 `contracts/` 下的文件（见第 1 节）。两者不一致时以合同文件为准，并当作缺陷修正。

## 1. 合同在哪里

| 合同 | 权威文件 | 生成物 | 谁写 |
|---|---|---|---|
| HTTP | `apps/api` 代码 → `contracts/openapi.json` | `contracts/typescript/schema.d.ts`、`client.ts` | GPT（`uv run python tools/export_contracts.py`） |
| 云端事件 | `contracts/event.schema.json` | — | GPT |
| 原生桥 v1 | `contracts/bridge/v1/*.schema.json`（B0 新建：每个操作一个请求和返回结构、每个事件一个结构） | `contracts/typescript/bridge.d.ts`（B0 新建生成脚本） | GPT；Swift 端用 `Codable` 对应，测试里用样例校验结构 |
| 壳通道 `shell` | `contracts/bridge/v1/shell.schema.json` | 同上 | Claude（两端都是 Claude 的代码） |

前端不手写这些类型，只从生成物引入。

## 2. 总规则

1. **只加不改**。新字段一律可选；旧字段要改含义，就加新字段或新操作，旧的至少保留一个版本，写进变更记录。
2. **命名**：HTTP 用 snake_case（沿用现状）；原生桥用 camelCase（沿用现状，例如 `nextCursor`、`mimeType`）。同一条通道里不混用。
3. **时间**：RFC 3339 UTC 字符串。时长用毫秒整数（`…Ms`）。
4. **分页**：游标不透明，前端原样回传；没有 `nextCursor` 就是到底了。默认 50 条，最多 200 条。
5. **幂等**：所有写操作带前端生成的 `operationID`（HTTP 是 `Idempotency-Key` 头）。重试时原样复用；结果未知时不换新的。
6. **修订号**：可被多人或多窗口修改的对象带 `revision`。改的时候带上 `baseRevision`（HTTP 是 `If-Match`）；冲突返回当前值，由前端决定怎么合并。
7. **状态只说真话**：返回里的状态必须是已经发生的事实。不确定就返回 `unknown`，不要乐观地报成功。
8. **错误要能被程序识别**：每个错误都有稳定的错误码（见第 4 节），界面按错误码决定怎么处理，文字只用来显示。

## 3. 原生桥的封包（v1，沿用现状并补充）

请求（网页 → 原生）：`window.webkit.messageHandlers[channel].postMessage(msg)`

```ts
type Channel = 'workbench' | 'agentSession' | 'shell';
interface BridgeRequest { id: string /* UUID */; op: string; expectedActorID?: string; [arg: string]: unknown }
```

回复（原生 → 网页）：`workbench` 使用 `fde-workbench-response`，`agentSession` 使用 `fde-agent-response`。事件名沿用已有客户端，不按通道名拼接；`shell` 独立定义。

```ts
type BridgeReply =
  | { id: string; ok: true; result: unknown }
  | { id: string; ok: false; error: string /* 给人看的话 */; errorCode?: ErrorCode /* v1.1 新增 */; retryable?: boolean; details?: Record<string, unknown> };
```

- `workbench` 通道除 `bootstrap` 外都要带 `expectedActorID`，身份变了直接拒绝（现状，保持）。
- 前端等 120 秒没有回复就报"本机操作尚未返回"，**不自动重发**（现状，保持）。
- `bootstrap` 的返回增加 `bridgeVersion: '1.1'` 和 `capabilities: string[]`（v1.1 新增），前端按能力开功能。

推送事件（原生 → 网页）：`CustomEvent('fde-…', { detail })`。所有新事件的 `detail` 带递增的 `seq`，前端丢弃比已处理的更旧的事件；发现跳号时调用对应的 `snapshot` 或 `read` 补齐。

## 4. 错误码

| 错误码 | 什么时候 | 界面怎么做 |
|---|---|---|
| `invalidArgument` | 参数不对 | 显示原因，保留输入 |
| `notFound` | 对象不存在或无权看 | "找不到了"，提供返回 |
| `conflict` | 修订号冲突；`details.current` 是当前值 | 显示差异，让你选 |
| `needsConsent` | 某个 CLI 在某个工作区第一次运行；`details: { tool, workspace }` | 调 `requestConsent`，弹原生确认 |
| `needsLogin` | CLI 或云端未登录 | 给"去登录"按钮 |
| `notInstalled` | CLI 没装 | 给"安装"按钮 |
| `unavailable` | 本机服务没就绪、离线 | 显示状态，`retryable: true` 时可重试 |
| `tooLarge` | 超出限制；`details.limit` | 写明限制 |
| `identityChanged` | 账号切换了 | 刷新页面状态 |
| `permissionDenied` | 身份仍有效，但没有此操作的权限 | 显示原因，不自动重试 |
| `unknownOutcome` | 写入后丢失回执，结果不确定 | 查看对象当前状态，不自动重发 |
| `cancelled` | 你取消了 | 不提示 |
| `internal` | 其他 | "出错了"＋可复制的诊断编号 |

HTTP 沿用 `application/problem+json`：`{ type, status, code, detail, correlation_id, ...extra }`（`apps/api/fde/core/errors.py`）。HTTP 的 `code` 与上表对应，例如 `revision_required`（428）、`revision_conflict`（409）。

## 5. 共用的状态词表

### 5.1 保存回执 `SaveReceipt`（投递、随手记、录音封存、上传共用）

```ts
type ReceiptState = 'accepted' | 'saving' | 'savedLocal' | 'syncing' | 'synced' | 'failed' | 'unknown';

interface SaveReceipt {
  operationID: string;                 // 前端生成；重试复用
  objectType: 'material' | 'note' | 'capture' | 'upload';
  objectID?: string;                   // savedLocal 之后才有
  name: string;                        // 文件名，或"随手记"、"录音 14:02"
  bytes?: number; bytesDone?: number;  // 有进度时给
  state: ReceiptState;
  error?: { code: ErrorCode; message: string; retryable: boolean };
  updatedAt: string;
}
```

- 状态只往前走：`accepted → saving → savedLocal → syncing → synced`；任何一步都可能变成 `failed`；重试后回到 `saving`，`operationID` 不变。
- Web 端没有本机这一步：`accepted → saving → synced`。
- 应用重启后无法确定结果的，报 `unknown`，界面显示"状态未知 · 查看"。

### 5.2 会话目录

```ts
type ToolID = 'claude' | 'codex' | 'antigravity' | 'dsh' | 'piagent'; // Pi 的既有线协议标识
type SessionState = 'running' | 'waitingForYou' | 'stopped' | 'ended' | 'disconnected';

interface SessionSummary {
  id: string;
  title: string;
  tool: ToolID;
  projectID?: string;                  // 没有就是"未归项目"
  state: SessionState;
  archived: boolean; pinned: boolean; unread: boolean;
  lastActivityAt: string; createdAt: string;
  persona?: { id: string; name: string; version: number };
  workspace?: { path: string; worktree?: { branch: string; path: string } };
  origin: 'local' | 'imported';        // imported = CLI 自己已有的历史
  can: { send: boolean; resume: boolean; stop: boolean };
  revision: number;                    // 组织属性（标题、项目、置顶、归档）的修订号
}

interface SessionGroup {                // 侧栏分组的计数，组收起时也要显示
  projectID: string | null; projectName?: string;
  count: number; runningCount: number; unreadCount: number;
}
```

### 5.3 消息分页

```ts
interface Message {
  id: string; seq: number; turnID?: string;
  role: 'user' | 'assistant' | 'tool' | 'system' | 'error';
  createdAt: string;
  text?: string;                       // 显示用，可能截断
  truncated?: boolean;                 // 为 true 时完整内容已落盘，用 readFull 取
  tool?: { name: string; summary: string; status: 'running' | 'done' | 'failed'; inputPreview?: string; outputPreview?: string };
  permission?: {                       // CLI 请求执行某个工具时（例如 DSH），会话进入 waitingForYou
    requestID: string; title: string; detail?: string;
    options: ('allow' | 'allowAlways' | 'deny')[];
    state: 'pending' | 'allowed' | 'denied' | 'expired';
  };
  attachments?: AttachmentRef[];
}

interface AttachmentRef { fileToken?: string; materialID?: string; versionID?: string; name: string; kind: 'file' | 'folder' | 'material' }

interface MessagePage {
  messages: Message[];                 // 按 seq 升序
  beforeCursor?: string;               // 还有更早的
  complete: boolean;                   // 已经到第一条
  lastSeq: number;
}

interface Anchor { messageID: string; seq: number; at: string; preview: string }   // 定位条用，只含你发的消息

interface Turn { id: string; startedAt: string; endedAt?: string; effective?: EffectiveConfig }
```

### 5.4 CLI 能力和实际配置

```ts
interface ConfigValue<T = string> {
  value?: T;
  source: 'cli-report' | 'session' | 'flag' | 'config-file' | 'unknown';
  sourcePath?: string;                 // 例如 ~/.codex/config.toml
}

interface EffectiveConfig {             // 每一轮记录一次
  model: ConfigValue; effort: ConfigValue; permissionMode: ConfigValue;
  persona?: { id: string; version: number };
  reportedAt: string;
}

interface ToolCapability {
  tool: ToolID; displayName: string;
  install: 'notInstalled' | 'installing' | 'installed' | 'needsLogin' | 'ready' | 'failed';
  version?: string;
  structured: 'full' | 'terminalOnly';   // DSH 接不上 ACP 时为 terminalOnly
  models: { id: string; label: string }[];
  modelsSource: 'cli' | 'config' | 'builtin' | 'unknown';
  efforts: string[];
  permissionModes: { id: string; label: string; fullAccess: boolean }[];
  defaults: { model: ConfigValue; effort: ConfigValue; permissionMode: ConfigValue };   // 没读到就 source='unknown'，不拿列表第一项充数
  supports: { resume: boolean; images: boolean; folders: boolean; worktree: boolean };
  problems?: { code: string; message: string }[];   // 例如"配置文件第 40 行的数组读不懂，已跳过"
  checkedAt: string;
}
```

界面怎么显示模型胶囊（前端规则，写在这里方便对照）：

| 情况 | 显示 |
|---|---|
| 本会话指定了 | `本会话指定 · {value}` |
| 还没有任何一轮回报 | `跟随 CLI · {defaults.model.value}`，悬停显示 `sourcePath`；`source='unknown'` 时只写"跟随 CLI" |
| 最近一轮 `effective.model.source = 'cli-report'` | `本轮实际 · {value}` |

### 5.5 采集快照

```ts
interface CaptureSnapshot {
  seq: number;
  captureID?: string;
  state: 'idle' | 'starting' | 'recording' | 'paused' | 'stopping' | 'sealed' | 'failed';
  mode?: 'audio' | 'screen';
  startedAt?: string;
  activeDurationMs: number;            // 不含暂停的时长
  observedAt: string;                  // 生成快照的时间；界面用"activeDurationMs + 现在 − observedAt"走秒，不自己累加
  markerCount: number;
  sources: { mic?: boolean; systemAudio?: boolean; screen?: { kind: 'display' | 'window' | 'area'; label: string } };
  originWindowID?: string;             // 从哪个窗口发起
  projectID?: string;                  // 明确从项目里开始时才有
  error?: { code: ErrorCode; message: string };
}
```

### 5.6 组织命令（改标题、归项目、置顶、归档）

```ts
interface OrganizationCommand {
  operationID: string;
  objectType: 'session' | 'material' | 'capture' | 'note';
  objectID: string;
  baseRevision: number;
  changes: { title?: string; projectID?: string | null; pinned?: boolean; archived?: boolean };
}
interface OrganizationResult { revision: number; receipt: SaveReceipt }
```

- 归项目只改关联，**不改可见范围**。
- 运行状态的同步不会覆盖组织属性（两者各自有修订号）。

## 6. 原生桥操作清单

"现有"表示今天已经有，保持兼容；"新增"标出由哪个后端包实现。

### 6.1 `workbench` 通道

| 操作 | 状态 | 参数 → 返回 |
|---|---|---|
| `bootstrap` | 现有，B0 补字段 | → `{ actor, …, bridgeVersion, capabilities }` |
| `status`、`request`、`preferencesGet`、`preferencesSet`、`nativeLogin`、`openCloud`、`openSync`、`openSettings`、`openTerminal` | 现有 | 不变 |
| `materialsList`、`materialRead`、`materialPreview`、`materialOpen`、`materialSave`、`materialAssign` | 现有 | `materialsList` 增加 `cursor`、`limit`、`filter`（`inbox`、类型、项目）→ `Page<Material>`（B1） |
| `importFiles` | 现有，**过渡期保留** | 走字节，受 20 个、10 MB 限制；F1 改用 `intakeEnqueue` 后标记弃用 |
| `assetUpload`、`assetUploadsList`、`assetUploadRead`、`assetExport`、`assetDownload` | 现有 | 不变 |
| `intakeEnqueue` | 新增 B1 | `{ items: ({ fileToken } \| { text } \| { url })[], projectID?, origin: { windowID, zone: 'titlebar' \| 'composer' \| 'materials' \| 'quickNote' } }` → `{ batchID, receipts: SaveReceipt[] }` |
| `intakeRetry` | 新增 B1 | `{ operationID }` → `SaveReceipt` |
| `intakeList` | 新增 B1 | `{ batchID? }` → `SaveReceipt[]`（窗口重开后恢复回执列表） |
| `noteSave` | 新增 B1 | `{ operationID, text, draftID?, captureID?, projectID? }` → `SaveReceipt` |
| `noteDraftGet`、`noteDraftPut` | 新增 B1 | `{ draftID }` → `{ text, updatedAt }`；`{ draftID, text }` → `{ updatedAt }`（每次都落盘） |
| `captureSnapshot` | 新增 B1 | → `CaptureSnapshot` |
| `captureStart`、`capturePause`、`captureStop`、`captureMark` | 现有，B1 改返回 | `captureStart { mode, originWindowID, projectID?, screen? }` → `CaptureSnapshot`；`captureStop` → `SaveReceipt`；`captureMark { note? }` → `{ markerID, atMs }`（已落盘才返回） |
| `captureResume` | 新增 B1 | → `CaptureSnapshot` |
| `capturePromptClaim` | 新增 B1 | `{ captureID, windowID }` → `{ claimed: boolean }`（整次录制只有一次 `true`） |
| `organize` | 新增 B4 | `OrganizationCommand` → `OrganizationResult` |

事件：

| 事件 | 状态 | `detail` |
|---|---|---|
| `fde-workbench-changed`、`fde-materials-changed`、`fde-permissions-changed`、`fde-logout`、`fde-online`、`fde-admin-locked`、`fde-quick-capture` | 现有 | 不变 |
| `fde-intake-changed` | 新增 B1 | `{ seq, batchID, receipts: SaveReceipt[] }`（只带变化的） |
| `fde-capture-changed` | 新增 B1 | `CaptureSnapshot`（状态变化时发） |
| `fde-capture-level` | 新增 B1 | `{ seq, level: number /* 0–1 */ }`，最多每秒 10 次，只在录制时发 |
| `fde-note-draft-changed` | 新增 B1 | `{ seq, draftID, updatedAt }`（另一个窗口改了同一份草稿） |
| `fde-native-drop` | 新增，Shell 发（Claude） | `{ x, y, windowID, files: FileToken[] }`；文件令牌由 WorkbenchCore 的 `IntakeQueue.register(urls)` 生成（GPT） |

```ts
interface FileToken { token: string; name: string; bytes: number; kind: 'file' | 'folder'; uti?: string }   // 只在本次运行有效
```

### 6.2 `agentSession` 通道

| 操作 | 状态 | 参数 → 返回 |
|---|---|---|
| `capabilities` | 现有，B3 改结构（只加字段） | → `ToolCapability[]` |
| `installStatus`、`installCLI` | 现有，B3 | 安装状态并入 `ToolCapability.install`；安装输出用事件 `fde-cli-install-output` 推送 |
| `list` | 现有，B2 加参数 | `{ cursor?, limit?, q?, projectID?: string \| 'none', archived?, pinned? }` → `Page<SessionSummary>` |
| `groups` | 新增 B2 | `{ archived? }` → `SessionGroup[]` |
| `read` | 现有，B2 改为分页 | `{ sessionID, beforeCursor?, afterSeq?, limit? }` → `MessagePage` |
| `readFull` | 新增 B2 | `{ sessionID, messageID }` → `{ text }`（截断消息的完整内容） |
| `anchors` | 新增 B2 | `{ sessionID }` → `Anchor[]` |
| `turns` | 新增 B3 | `{ sessionID, turnIDs? }` → `Turn[]` |
| `create` | 现有 | 可能返回 `needsConsent`；不再弹 `NSAlert` |
| `send` | 现有 | 增加 `operationID`；可能返回 `needsConsent` |
| `stop`、`rename`、`archive`、`configure`、`chooseWorkspace`、`chooseFiles`、`readFile`、`listFiles`、`attachFiles`、`openBrowser`、`refreshContext`、`historyList`、`historyOpen` | 现有 | `chooseFiles` 返回 `FileToken[]`（B1）；`configure` 失败必须报错，不能吞掉（B3） |
| `pin` | 新增 B2 | `{ sessionID, pinned, baseRevision }` → `{ revision }`（B4 之后改走 `organize`） |
| `requestConsent` | 新增 B2 | `{ tool, workspace }` → `{ granted: boolean }`。原生弹一次确认（界面由 Shell 实现），同意后记住，网页不能自己授权 |
| `consentList`、`consentRevoke` | 新增 B2 | → `{ tool, workspace, grantedAt }[]`；`{ tool, workspace }` → `{}`（设置页撤销） |
| `respondPermission` | 新增 B2 | `{ sessionID, requestID, decision: 'allow' \| 'allowAlways' \| 'deny' }` → `{ state }`；只接受该会话里仍是 `pending` 的请求 |
| `draftGet`、`draftPut` | 新增 B2 | `{ key }` → `{ text, attachments, updatedAt }`；`key` 是会话 ID 或 `new:<projectID>` |
| `worktreeCreate` | 新增 B4 | `{ workspace }` → `{ branch, path }`（分支名不会撞；永不自动删除） |

事件：

| 事件 | 状态 | `detail` |
|---|---|---|
| `fde-agent-changed` | 现有，B2 加字段 | `{ seq, sessionID, kind: 'messages' \| 'state' \| 'summary', lastSeq? }` |
| `fde-cli-changed` | 现有，B3 | `{ seq, tools: ToolID[] }`（之后调 `capabilities` 取新值） |
| `fde-cli-install-output` | 新增 B3 | `{ seq, tool, line, stream: 'stdout' \| 'stderr' }` |
| `fde-agent-roles`、`fde-agent-draft`、`fde-agent-active` | 现有 | 不变 |

### 6.3 `shell` 通道（Claude 两端都写，列在这里只为完整）

| 操作 | 参数 → 返回 |
|---|---|
| `windowStartDrag` | `{}`：在标题栏空白处按下时调用，原生用当前鼠标事件拖动窗口 |
| `windowZoom` | `{}`：标题栏双击，遵循系统"双击标题栏"设置 |
| `openWindow` | `{ route }` → `{ windowID }` |
| `reportState` | `{ windowID, route, sidebar: { open, width }, inspector: { open, tab, width } }`：节流上报，原生保存，重开窗口时还原 |
| `dictationStart` | `{}` → `{ started: boolean }`：对当前聚焦的输入框启动 macOS 系统听写，文字直接进草稿，不自动发送；系统听写关闭时返回 `false`，界面隐藏听写胶囊 |

## 7. HTTP 新增（形状先定，路径以 OpenAPI 为准）

| 接口 | 包 | 用途 | 返回要点 |
|---|---|---|---|
| `GET /v1/agent-sessions` 增加 `cursor`、`limit`、`q`、`project_id`、`archived` | B2 | Web 只读会话目录、管理里的会话副本 | `{ items, next_cursor }` |
| `POST /v1/organization/commands` | B4 | 组织命令 | `{ revision, receipt }`；冲突 409 带当前值 |
| 设备证明与凭据轮换 | B4 | 重登沿用原设备 | 前端不直接调用 |
| `GET /v1/search/objects?q&types&project_id&cursor` | B5 | ⌘K、搜索页 | `items: { type, id, title, snippet, project_id?, updated_at }[]` |
| 雷达刷新作业、条目的 `summary_kind: 'excerpt' \| 'ai_summary'` | B5 | 雷达名实相符 | 刷新返回作业 ID；条目带上次刷新时间和失败原因 |
| `GET /v1/projects/{id}/overview` | B6 | 项目一页的首屏 | 项目、健康度、里程碑、最新项目更新、各分区数量 |
| 项目更新的客户可见预览 | B6 | 发布前看客户会看到什么 | 与门户返回同一结构 |
| `GET /v1/me/overview`（可选） | B6 | 我的工作 | `{ continue, to_organize, waiting }`；没有时前端分别调用已有接口 |

## 8. 变更记录

### B0 兼容基线

- 既有 Agent 请求的会话标识为 `conversationID`；后文规划的 `sessionID` 只能作为新增别名，不能替换旧字段。既有 `read` 返回 `conversation`、`messages`、`attachments`，分页能力以追加字段或新操作提供。
- `capabilities` 目前按单个 `tool` 查询，`list` 返回 `{ items }`；B0 保留这些返回形状。计划中的能力字段在实际服务完成后才对外声明。
- `historyRead`、`personas`、`persona`、`newWindow` 也是既有操作，机器合同必须覆盖。`capturePromptClaim` 已有实现，B1 将补持久化而非删除旧操作。
- Windows 可检查 API/事件/原生桥合同；文档解析的开发子进程必须有资源限制能力，否则明确返回 `unavailable`，不能静默降级为无限制解析。生产仍要求无网络容器。

| 日期 | 版本 | 改了什么 | 谁 |
|---|---|---|---|
| 2026-12-03 | 草案 | 首次写下合同；桥封包、错误码、状态词表、操作清单 | Claude |
| 2026-12-03 | B0 兼容基线 | 校准响应事件名、Pi 标识、会话字段及既有返回；明确 Windows 合同检查与解析能力边界 | GPT |
| 2026-12-03 | 桥 v1.1 候选 | 51 个既有操作的请求/结果结构、13 个事件、生成 TypeScript；新增版本握手及错误码，保留旧字段和响应事件；`permissionDenied` 与 `unknownOutcome` 区分权限拒绝和未知写结果 | GPT |
| （B0 完成时） | 桥 v1.1 冻结 | `contracts/bridge/v1` 落地；`bootstrap` 加 `bridgeVersion`、`capabilities`；回复加 `errorCode`、`retryable` | GPT |

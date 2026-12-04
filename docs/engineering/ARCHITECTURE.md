# 架构、分工与扩展点

> 读者：GPT（后端）和 Claude（前端）。先读本文，再读 `CONTRACTS.md`，然后读自己那份计划（`BACKEND_PLAN.md` 或 `FRONTEND_PLAN.md`）。
> 基线：main `2ab551c`（2026-12-03）。技术底座不换：FastAPI + PostgreSQL 模块化单体、后台作业租约、不可变文件版本、SwiftUI + WKWebView 外壳、React + Vite + TanStack Query。

## 1. 系统图

```
┌──────────────────────────────── Mac 客户端（apps/mac）────────────────────────────────┐
│                                                                                       │
│  Shell（SwiftUI / AppKit）· Claude                    WKWebView                        │
│  窗口与窗口状态、菜单栏、全局热键、随手记悬浮面板、     ┌─────────────────────────────┐  │
│  录屏范围选择、首次授权确认、系统通知、听写            │ apps/desktop（Mac 入口）       │  │
│        │ 调用服务                                      │  └ packages/app 壳＋功能模块   │  │
│        ▼                                               │    （Mac 平台适配）· Claude    │  │
│  WorkbenchCore（Swift）· GPT                           └──────────────┬──────────────┘  │
│  采集、本地资料、投递队列、随手记存储、CLI 会话、        原生桥 v1      │                 │
│  CLI 能力与配置、工作树、同步、DurableStore（SQLite） ◀── Bridge/ 处理器 · GPT ◀──┘      │
│                                                                                       │
└───────────────────────────────────────┬───────────────────────────────────────────────┘
                                        │ HTTPS（OpenAPI 合同）
  浏览器：apps/web（packages/app ＋ Web 平台适配）· Claude ───┤
  浏览器：apps/portal（客户门户）· Claude ───────────────────┤
                                        ▼
  apps/api（FastAPI，21 个业务域 + core）· GPT ──── PostgreSQL、对象存储
  workers/processing（转写、解析、OCR、向量、雷达刷新等作业）· GPT
  infra/（部署、预览解析器）· GPT
```

一句话分工：**用户看得见、点得到的归 Claude；数据、执行、存储、协议归 GPT；两边只通过 `CONTRACTS.md` 里的合同说话。**

## 2. 文件归属

| 路径 | 负责人 | 说明 |
|---|---|---|
| `apps/web`、`apps/portal`、`apps/desktop` | Claude | 只做入口和平台适配；功能代码在 `packages/app` |
| `packages/app`（新建） | Claude | 壳和全部功能模块，Web 与 Mac 共用 |
| `packages/ui`、`packages/workbench`、`packages/viewers` | Claude | 样式与组件、路由与请求、预览器 |
| `tools/frontend/`、`tests/browser/`、`package.json` | Claude | 前端检查与浏览器测试 |
| `DESIGN.md`、`docs/design/`、`docs/product/` | Claude | GPT 只读 |
| `apps/mac/Sources/WorkbenchDesktop/Shell/`（新建）与 B0 拆分后留下的界面文件：`Main.swift`、`AgentWindow.swift`、`DesktopViews.swift`、`WebSurfaces.swift`、`LocalWorkbenchSurface.swift`、`PreviewBrowser.swift`、`DesktopModel.swift` 里剩下的界面状态 | Claude | Mac 上用户看得见的部分 |
| `apps/api`、`workers`、`infra`、`alembic`、`tools/*.py`（除 `tools/frontend`）、`tests/*.py` | GPT | |
| `contracts/`（`openapi.json`、`typescript/`、`event.schema.json`、新建的 `bridge/`） | GPT 生成，Claude 审阅 | 前端只读生成结果，不手改 |
| `apps/mac/Sources/WorkbenchCore/**`、`WorkbenchAgent`、`WorkbenchAPI`、`CWorkbench`、`CSQLite`、`apps/mac/Tests`、`Package.swift` | GPT | |
| `apps/mac/Sources/WorkbenchDesktop/Bridge/`（B0 新建，由 `DesktopChatAdapter.swift`、`DesktopWorkbenchAdapter.swift` 拆出）、`NativeLoginSession.swift`、`NativeAgentClient.swift` | GPT | 原生桥的服务端 |
| `.github/workflows/backend.yml` | 分区负责 | `backend`、`mac-core` 两个任务归 GPT；`web` 任务归 Claude |
| `docs/engineering/CONTRACTS.md`、`docs/README.md` 的状态表 | 共同 | 各自改自己的行；合同改动必须写变更记录 |

**规则**：不改对方的文件。确实需要对方配合时，在 `docs/README.md` 的"待对方处理"表里加一行（谁、什么、为什么、合同位置），不要顺手改。

`DesktopModel.swift` 现在两边的东西都有。B0 由 GPT 把引擎逻辑搬进 WorkbenchCore 服务；搬完后这个文件只剩窗口、菜单栏、面板这些界面状态，归 Claude。

## 3. 分层和依赖规则

### 3.1 前端

```
apps/web ─┐                     ┌─ packages/ui        样式（tokens、ui.css、app.css）＋ 展示组件（src/）
apps/desktop ─→ packages/app ──┼─ packages/workbench  路由、请求、原生桥客户端、查询键、hooks（不含样式和页面）
apps/portal ──────────────────┴─ packages/viewers    预览器、上传
```

| 规则 | 现在的问题 | 怎么检查 |
|---|---|---|
| 应用之间不互相引用 | `apps/desktop/src/Workbench.tsx` 直接从 `apps/web/src` 引入 9 个模块 | `check-boundaries.mjs` |
| 门户只用 `ui`、`workbench`、`viewers` | 已有检查 | 同上 |
| 功能模块之间不引用对方内部文件；跨功能只用对象引用和路由（`openObject({ type, id })`） | 页面之间直接互相引入 | 同上（F0 扩充） |
| `packages/ui` 不请求数据、不引用 `workbench` | `packages/workbench/src/ui.tsx`（881 行）里是界面组件 | F0 搬到 `packages/ui/src` |
| 组件里没有十六进制颜色和行内样式 | `lively.css`、多处 `style={{…}}` | frontend-taste 检查脚本 |
| 原生能力只经过平台适配，不在页面里判断 `isNative()` | 多处分支判断 | 代码审阅 ＋ 边界脚本 |

### 3.2 后端

- 每个业务域一个目录：`routes.py`（HTTP）、`service.py`（逻辑）、`models.py`（表）、`responses.py`（返回结构）。域之间只能调用对方的 `service`，不能引用对方的 `models`。`.importlinter` 已经有 19 条这样的规则；**`materials`、`personas` 两个域还没有规则**，其他规则的禁止清单里也缺 `radar`、`personas`、`materials` 的 `models`（B0 补上）。
- 后台作业：每种作业一个类型，幂等、带租约、可重试；进度以事件形式发出，前端只显示，不推算。
- WorkbenchCore：只放服务，不引用 SwiftUI。Bridge 处理器只做"桥上的消息 ↔ 服务调用"的翻译，不写业务逻辑。

## 4. 扩展点：新功能怎么接

| 要加什么 | 做法 | 不需要动 |
|---|---|---|
| 一个新页面或功能 | `packages/app/src/features/<名字>/` 里写一个 `FeatureModule`（路由、侧栏入口、⌘K 命令、检查器标签、对象类型、需要的平台能力），在注册表加一行 | 壳、其他功能 |
| 一种新对象（例如"会议"） | 注册 `ObjectType`：图标、标题、路由、可用的检查器标签 | 搜索、⌘K、引用、通知会自动认识它 |
| 一个新的 HTTP 能力 | 在对应域里加接口 → `tools/export_contracts.py` 导出 → 前端用生成的类型 | 其他域 |
| 一个新的原生能力 | 在 `contracts/bridge/v1` 里追加操作和事件 → GPT 实现服务和处理器 → Claude 在原生桥客户端加方法、在平台能力表加一项 | 已有操作 |
| 一个新的 CLI | 在 WorkbenchCore 实现 `CLIAdapter`（能力、实际配置解析、启动/恢复/发送/停止、事件解析） | 界面自动出现在 CLI 胶囊和设置里 |
| 一种新的作业 | worker 里加作业类型 ＋ 进度事件；资料处理阶段词表加一项 | 界面按词表显示 |
| 一种新的采集来源 | `CaptureService` 加来源，`CaptureSnapshot.sources` 加一项 | 胶囊和菜单栏 |

前端功能模块的接口（F0 落地，放在 `packages/app/src/registry.ts`）：

```ts
export interface FeatureModule {
  id: string;                          // 'sessions'
  routes: RouteDef[];                  // { path: '/agents/:id', view: lazy(() => import('./SessionView')) }
  nav?: NavEntry;                      // 侧栏固定入口（只有四个主入口和设置、管理用）
  sidebar?: SidebarSection;            // 侧栏中段的目录（例如会话目录）
  commands?: Command[];                // ⌘K 里的动作
  inspectorTabs?: InspectorTab[];      // 当前对象是本功能的对象时，检查器显示哪些标签
  objectTypes?: ObjectType[];          // 'session' | 'material' | ...：怎么显示、怎么打开
  requires?: Capability[];             // 需要的平台能力；Web 上缺了就只读或隐藏
}

export interface Platform {
  kind: 'mac' | 'web';
  capabilities: ReadonlySet<Capability>; // 'capture.audio' 'capture.screen' 'quickNote.panel' 'intake.native'
                                         // 'sessions.local' 'dictation' 'window.multi' ...
  intake: IntakeService;                 // 投递：Mac 走原生队列，Web 走 HTTP 上传；回执状态相同
  notes: NoteService;                    // 随手记和草稿
  capture?: CaptureService;              // 只有 Mac
  sessions?: LocalSessionService;        // 只有 Mac
  window?: WindowService;                // 拖动窗口、新窗口、窗口状态
}
```

## 5. 三条关键数据流

**拖入文件**

```
标题栏松手 → platform.intake.enqueue(files)
  Mac：桥 intakeEnqueue（文件令牌）→ IntakeQueue 流式复制 → 每个文件发回执事件
       accepted → saving → savedLocal → syncing → synced（或 failed，可单独重试）
  Web：HTTP 上传（Idempotency-Key）→ accepted → saving → synced（或 failed）
→ 右下角回执列表逐行更新；全部完成后收起成一条"已保存 25 个 · 撤销 · 归到项目"
```

**录音**

```
⌥⌘R（Carbon 全局热键，不激活应用）→ Shell → CaptureService.start
→ CaptureSnapshot（唯一状态来源）变化 → 事件 fde-capture-changed（带序号）
→ 标题栏胶囊、菜单栏、所有窗口同时更新
停止 → 封存 → 回执 savedLocal → 认领"归项目提示"（只成功一次）→ 在发起窗口出现提示
```

**会话的一轮**

```
输入框发送（operationID）→ 桥 agentSession.send → AgentSessionService → CLIAdapter
→ CLI 的初始化事件里读到实际模型和权限模式 → 存成本轮的 EffectiveConfig
→ 事件 fde-agent-changed {sessionID, seq} → 前端用 agentSession.read(afterSeq) 取增量
→ 消息区追加；这一轮末尾显示"本轮实际 · …"
```

## 6. 本机和云端各存什么

| 数据 | 本机（DurableStore） | 云端（PostgreSQL） | 冲突规则 |
|---|---|---|---|
| 录音、录屏原件 | 先存这里 | 同步后存一份 | 原件不可变，只追加版本 |
| 随手记、草稿 | 实时落盘 | 保存后同步 | 草稿只在本机；保存的版本走修订号 |
| 会话正文 | 分段存储 | 获准时同步元数据和副本 | 只有原设备写；重登沿用原设备身份（B4） |
| 会话的组织属性（标题、项目、置顶、归档） | 本地副本 | 权威版本 | `OrganizationCommand` 带修订号，运行同步不覆盖 |
| 项目、需求、任务、交付 | 只缓存 | 权威 | `If-Match` 修订号 |
| CLI 配置 | 只读各家配置文件 | 不上传 | — |
| 窗口状态 | Shell 自己保存 | 不上传 | — |

## 7. 兼容和演进

1. **合同只加不改**：新字段可选；要改语义就加新字段或新操作，旧的至少保留一个版本并写进 `CONTRACTS.md` 的变更记录。
2. **数据库迁移先读后写**：先上能读新旧两种格式的代码，再迁移数据，最后去掉旧格式。
3. **桥的版本握手**：`bootstrap` 返回 `bridgeVersion` 和能力列表；前端按能力启用功能，不按应用版本号判断。
4. **新旧界面过渡**：新壳在 `packages/app` 里做，旧页面在 F1–F5 期间保留；设置里有"使用新界面"开关（F1 默认关、F2 完成后默认开、F6 删掉旧代码和开关）。过渡期间旧界面只修缺陷，不加功能。
5. **不退化清单**：`docs/product/FEATURE_MAP.md` 第 3 节列出每个旧入口的新位置。删旧代码之前，逐行确认新位置已经可用。

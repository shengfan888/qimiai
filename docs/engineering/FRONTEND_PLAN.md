# 前端开发计划（Claude 执行）

> 设计规范：根目录 `DESIGN.md`。功能分布和"旧入口去哪了"：`docs/product/FEATURE_MAP.md`。接口：`CONTRACTS.md`。
> 原则：一套壳、一套变量、一套组件；Web 和 Mac 共用功能代码；状态按合同的词表如实显示；旧功能逐项有新位置之后，才删旧代码。

## 1. 现状要解决的问题

| 问题 | 证据 | 处理 |
|---|---|---|
| 两套样式叠在一起：石墨变量 ＋ 手写十六进制的 `lively.css`，蓝、橙两种强调色 | `packages/ui/styles/lively.css`（728 行）、`workbench.css:1-4` 依次引入 | 换成 `atelier.css` ＋ `app.css`；F6 删除 `lively.css`、`graphite.css`、`studio/theme.ts` |
| 新旧两套页面并存，功能重复 | 见第 4 节 | 合并成功能模块 |
| Mac 入口直接引用 Web 应用的源码 | `apps/desktop/src/Workbench.tsx:2-13` 从 `apps/web/src` 引入 9 个模块 | 功能代码搬进 `packages/app`，两个入口都只挂载它 |
| 超大文件，改一处牵一片 | `ZeroModalAgentStudio.tsx` 1350 行、`StudioShell.tsx` 1326 行、`Work.tsx` 1163 行、`workbench/src/ui.tsx` 881 行 | 拆成功能模块，单文件尽量不超过 400 行 |
| 侧栏只显示最近 7 条会话 | `StudioShell.tsx:724` | 完整目录 |
| 拖入还没存就提示成功；第二次拖入在忙时被静默丢弃 | `StudioShell.tsx:353`、`Workbench.tsx:148-150` | 逐个回执、排队 |
| Web 拖入文件被丢弃，改成弹导入框 | `apps/web/src/App.tsx:82` | Web 平台适配直接上传 |
| 随手记正文只在组件内存，切页就丢 | `StudioShell.tsx:145` | 草稿落盘（Mac 走原生，Web 走本页存储并在保存后清除） |
| 浏览器检查的选择器和新界面不一致，CI 失败 | `tools/frontend/prepare-browser.mjs` | F0 已修，CI 通过 |

## 2. 目标目录

```
packages/
  ui/
    styles/
      tokens/base.css          尺度（来自 frontend-taste，不改）
      tokens/atelier.css       唯一方向
      ui.css                   通用组件（来自 frontend-taste，不改）
      app.css                  qimiai 的壳和业务组件
      index.css                按顺序引入以上文件；各入口只引这一个
    src/                       展示组件：Button、IconButton、Kbd、Tooltip、Menu、Popover、Dialog、Drawer、
                               Toaster（含撤销）、SaveReceipt、StatusDot、ToolTag、Avatar、Empty、Skeleton、
                               Seg、Tabs、Field、Icon（Lucide）
  workbench/
    src/runtime.tsx            路由（加路由表、参数、重定向、每窗口滚动恢复）
    src/api.ts                 HTTP 客户端（用 contracts 生成的类型）
    src/native/                原生桥客户端（用 contracts/typescript/bridge.d.ts；错误带 errorCode）
    src/hooks/                 useNativeEvent（按 seq 去重和补齐）、useReceipts、useCaptureSnapshot、useSessions …
  viewers/                     预览器与上传（基本不动）
  app/                         ← 新建：壳和功能模块，Web 和 Mac 共用
    src/registry.ts            FeatureModule、ObjectType、Capability（接口见 ARCHITECTURE.md 第 4 节）
    src/platform/              Platform 接口；mac.ts（原生桥）、web.ts（只用 HTTP）
    src/shell/                 AppShell、Titlebar、CaptureCapsule、Sidebar、SessionDirectory、ObjectHeader、
                               Inspector、CommandMenu、DropReceipts、CapturePrompt
    src/features/
      home/                    我的工作
      sessions/                会话页、消息、工具调用折叠、定位条、权限卡片
      composer/                输入框和配置胶囊（会话、首页、随手记共用）
      materials/               资料、详情、待整理、批量操作
      projects/                项目列表、一页、分区、对象页、项目更新
      radar/                   雷达
      search/                  搜索结果页（⌘K 在 shell 里）
      capture/                 随手记页面（Mac 悬浮面板加载的就是它）
      settings/                设置各分区
      admin/                   管理各分区
      notifications/           通知全部列表
    src/shared/                对象引用、项目选择器、时间与时长格式
    src/dev/                   开发用示例数据，界面上标"示例"，生产构建不打包
apps/
  web/src/main.tsx             mount(App, webPlatform)
  desktop/src/main.tsx         mount(App, macPlatform)
  portal/src/                  拆成页面文件，只用 packages/ui、workbench、viewers
apps/mac/Sources/WorkbenchDesktop/Shell/   Mac 界面壳（见第 6 节）
```

## 3. 阶段

每个阶段结束都要：通过 `npm run typecheck && npm run check:boundaries && npm run build`；在真实应用里走一遍改动的流程并截图；更新 `docs/README.md` 状态表；打一个能装的 Mac 包。

### F0 地基（现有界面不变）

- [x] 落地 `atelier.css`、`app.css`（都已写，原型 `docs/design/prototype/` 直接引用）、`styles/index.css`；`packages/app` 骨架：注册表、平台接口、空壳。
- [x] **兼容底线**：Mac 内嵌页按 macOS 15 的 WKWebView（Safari 18）做，原型只在 Chrome 里看过。Safari 18 缺两样，F0 先补：① 菜单和浮层的锚点定位（`position-area`、`anchor()`，Safari 26 才有）——在 `packages/ui` 加一个小的定位回退，只在 `CSS.supports('anchor-name: --a')` 为假时启用；分段控件和标签页的下划线已有 `@supports` 回退。② 输入框按内容长高（`field-sizing`）——用脚本按内容设高度。其余用到的新特性（`light-dark()`、`:has()`、`@starting-style`、`popover`、`linear()` 曲线）Safari 17.5 起都有。（回退在 `packages/ui/src/compat.ts`；在 Chrome 里设 `localStorage["fde.debug.compat"] = "safari18"` 可强制走回退）
- [x] 设置里加"使用新界面"开关：开时 `<html data-dir="atelier">` 并挂载新壳；关时仍是旧界面（石墨 ＋ `lively.css`）。过渡期旧界面只修缺陷。（偏好键 `fde.ui.shell`、`fde.ui.theme`；Mac 上存在原生偏好里；云端管理和管理镜像始终用旧界面）
- [x] 把 `packages/workbench/src/ui.tsx` 的展示组件搬到 `packages/ui/src`，旧路径先重新导出，避免一次改太多文件。
- [x] 原生桥客户端加类型和错误码（B0 合同落地前，先给现有操作写类型；落地后改为引用生成物）。
- [x] 扩充 `tools/frontend/check-boundaries.mjs`：应用之间不互相引用；门户规则不变；功能模块之间只经过 `shared` 和注册表；`packages/ui` 不引用 `workbench`。
- [x] 修 `tools/frontend/prepare-browser.mjs` 和 `tests/browser` 的选择器漂移，让 CI 的浏览器检查恢复。（四处：主导航标在 `<aside>` 上；管理区要先验证密码；新建项目移到 `#/management/projects`；"发布进度给客户"没有入口。顺带修了旧项目页的两个真缺陷：这组入口接回为"里程碑与客户进度"分区；同一项目里换网址（深链接、前进后退）时页面停在旧分区，改为跟着网址换）
- [ ] **验收**：CI 的 `web` 和 `backend` 里的浏览器检查通过；开关打开能看到空壳，关上一切照旧；在 macOS 15 的应用里打开新壳，菜单贴着按钮弹出、输入框能长高。（已验：CI 运行 47264880947 的 `web`、`backend` 通过，浏览器检查全部通过；`npm run check:shell` 在 Chrome 里走通开关、菜单位置、输入框长高、明暗、390px、切回旧界面，强制 Safari 18 回退同样通过，CI 的 `web` 任务也跑这一步。未验：macOS 15 真机截图。`mac-core` 仍因 Swift 依赖失败，归 B0）

### F1 壳：标题栏、侧栏、检查器、⌘K、投递

- 标题栏：收起侧栏、采集胶囊（平时状态，开始和停止接现有 `captureStart`/`captureStop`）、⌘K；整条是投递区。
- 侧栏：四个固定入口；会话目录（B2 的 `groups`、`list` 落地前，先用现有 `list` 在前端分组，**不截断**）；底部设置、管理、同步状态。
- 对象头部、检查器框架（图标标签栏、可拖宽、默认收起）、⌘K（先支持跳转和动作，B5 后接搜索）。
- 投递回执：B1 落地前用现有 `importFiles`，但回执如实显示（"保存中"直到返回，再显示"已存本机"或"失败"）；B1 落地后改用 `intakeEnqueue` 和 `fde-native-drop`。Web 端拖入直接上传。
- 撤销式轻提示（6 秒）；路由表、旧链接重定向（见第 5 节）。
- Mac 壳：透明标题栏、拖动和双击缩放、多窗口（同一种窗口，各自记住位置、路由、侧栏和检查器状态），见第 6 节。
- **验收**：FEATURE_MAP 第 3 节的每个旧入口在新壳里都能到达；第 50 个会话能在侧栏找到；拖 25 个文件，每个都有真实结果；开三个窗口退出重开，位置和打开的对象都恢复。

### F2 会话与输入框

- 会话页：消息、工具调用折叠、每轮"本轮实际"一行、定位条（用 `anchors`）、"有新内容"提示、权限卡片（`respondPermission`）。
- 输入框：配置胶囊（CLI、模型、强度、权限、角色、工作区、附件、听写），模型三种显示规则见合同 5.4；Enter 规则和 `isComposing`；拖入文件和文件夹。
- 新会话：沿用当前项目和最近的 CLI、工作区，缺什么才补；首次授权走 `requestConsent`，Shell 用原生面板确认（替换 `Shell/LegacyPresenters.swift`）。
- 每个会话单独的草稿、附件、滚动位置；Web 只读并提供"在 Mac 上继续"。
- 合并 `AgentWorkspace.tsx` 与 `ZeroModalAgentStudio.tsx`。
- **依赖**：B2、B3。
- **验收**：五个 CLI 各开一个会话，胶囊显示与 CLI 回报一致；20 MB 的会话能打开并翻到第一条；中文输入法选词按 Enter 不发送；授权每个 CLI 加工作区只问一次。

### F3 Mac 采集

- 全局热键（Carbon `RegisterEventHotKey`，不需要辅助功能权限）：⌥⌘R、⌥⌘S、⌥⌘N，可在设置里改，冲突时提示。
- 随手记悬浮面板：不激活应用的 `NSPanel`，里面是常驻的 WKWebView，加载 `capture` 功能的随手记页面（和主窗口同一个输入框组件）；保存后面板收起，焦点留在原来的应用。
- 录音中的胶囊：红点呼吸、计时（按快照推算）、电平条（`fde-capture-level`）、重点、暂停、停止；减弱动态效果时电平条静止。
- 菜单栏：现有 `MenuBarExtra`（`Main.swift:40`）加计时和暂停、停止、打重点。
- 录屏范围选择（系统的内容选择器）；开始录制不激活主窗口（现 `DesktopModel.swift:700` 会激活）。
- 停止后的归项目提示：只在发起窗口出现一次（`capturePromptClaim`）。
- **依赖**：B1。
- **验收**：在浏览器里按 ⌥⌘N 记一句、⌥⌘R 录一段，全程不切到 FDE；停止后只提示一次；退出重开，草稿还在。

### F4 资料、雷达、搜索

- 资料：卡片墙和列表、筛选、多选底部操作条（可撤销）、文稿式详情、检查器里的证据和详情；"归到项目"用 `organize`（B4）。
- 合并 `QuickCapture.tsx` 的归项目面板、`operations/Inbox.tsx`、`project/Assets.tsx`。
- 雷达三栏，标签按 `summary_kind` 显示"摘录"或"AI 摘要"（B5）。
- ⌘K 接 `/v1/search/objects`，搜索结果页。
- **依赖**：B1（分页）、B4、B5。

### F5 项目与门户

- 项目列表；项目一页（锚点分区）；需求、任务、交付的对象页；发布项目更新（B6）。
- 合并 `Projects.tsx` 的概览、`studio/ProjectOnePager.tsx`、`Work.tsx` 的各分区、`project/Executions.tsx`、`project/Intelligence.tsx`、`Conversations.tsx`。
- 门户：首页"需要你处理"；需求确认时变化和来源并排；交付验收；视觉用同一套变量，正文 16px，手机可用。
- **依赖**：B6。

### F6 设置、管理、收尾

- 设置各分区（CLI 安装输出、授权撤销、热键、外观）；管理各分区（二次验证在 B7）。
- 按 FEATURE_MAP 第 3 节逐行确认后，删除旧代码：`StudioShell.tsx`、`TodayFocus.tsx`、`ZeroModalAgentStudio.tsx`、`AgentWorkspace.tsx`、`QuickCapture.tsx`、`studio/theme.ts`、`operations/*`、`Work.tsx`、`lively.css`、`graphite.css`、`workbench.css` 里的旧规则，以及"使用新界面"开关。
- **验收**：不退化对照表逐行通过；`check.mjs` 对 `packages/ui/styles`、`packages/app` 无报错。

## 4. 合并重复的实现

| 重复的地方 | 保留为 | 删除 |
|---|---|---|
| `QuickCapture.tsx` 与 `StudioShell` 里的随手记浮层 | `features/capture` ＋ `shell/CapturePrompt` | 两者 |
| `AgentWorkspace.tsx` 与 `ZeroModalAgentStudio.tsx` | `features/sessions` ＋ `features/composer` | 两者 |
| `Projects.tsx` 的概览与 `ProjectOnePager.tsx` | `features/projects` 的一页 | 两者 |
| `Work.tsx`（需求、任务、客户提交、材料请求、交付、范围变更） | `features/projects/sections/*` | `Work.tsx` |
| `operations/*`（管理、收件箱、作业、搜索、设置） | `features/admin`、`materials`、`search`、`settings` | `operations/` |
| `packages/workbench/src/ui.tsx` | `packages/ui/src` | `ui.tsx` |
| `apps/desktop/src/Workbench.tsx` | `apps/desktop/src/main.tsx` 挂载 `packages/app` | `Workbench.tsx` |

## 5. 路由

| 路径 | 页面 | 旧路径 |
|---|---|---|
| `/` | 我的工作 | 同 |
| `/agents/new`、`/agents/:id` | 会话 | 同 |
| `/materials`、`/materials/:id` | 资料 | `/inbox` → `/materials?filter=inbox` |
| `/radar`、`/radar/:itemID` | 雷达 | 同 |
| `/projects`、`/projects/:id` | 项目列表、项目一页 | 同 |
| `/projects/:id/:type/:itemID` | 需求、任务、交付等对象页 | 旧的 `/projects/:id/:tab/:itemID` 按 FEATURE_MAP 2.5 映射 |
| `/search` | 搜索结果 | 同 |
| `/notifications` | 通知全部列表 | 同 |
| `/settings/:section` | 设置 | `/settings` |
| `/admin/:section` | 管理 | `/management`、`/jobs` → `/admin/jobs` |
| `/capture/note` | 随手记（Mac 悬浮面板加载） | 新 |

继续用 `packages/workbench/src/runtime.tsx` 的轻量路由，不引入新的路由库；路由表由各功能模块的 `routes` 汇总。

## 6. Mac 界面壳（`apps/mac/Sources/WorkbenchDesktop/Shell/`）

| 部件 | 做法 | 风险与对策 |
|---|---|---|
| 窗口 | 透明标题栏、内容铺满、隐藏标题；网页标题栏左侧给红绿灯留位；空白处按下调用 `shell.windowStartDrag`（用当前鼠标事件拖动），双击按系统设置缩放 | WKWebView 和标题栏的点击区域冲突：F1 第一天先做验证 |
| 多窗口 | 所有窗口同一种；窗口状态（位置、路由、侧栏、检查器）由壳保存在 Application Support，重开还原；恢复只重连，不重跑任务 | 现在 `DesktopModel.swift:69` 只存在内存，`AgentWindow.swift` 固定加载 `/agents` |
| 全局热键 | Carbon `RegisterEventHotKey` | 和其他应用冲突时在设置里提示 |
| 随手记面板 | `NSPanel`（不激活应用、浮在全屏应用上方）＋ 常驻 WKWebView | 不激活面板里的输入法和焦点：F3 第一天先验证；不行就退回 SwiftUI 输入框，颜色和圆角从 `atelier.css` 导出为 Swift 常量 |
| 菜单栏 | 现有 `MenuBarExtra` 加计时和操作 | |
| 拖入 | WKWebView 子类在拖放时拿到文件地址，交给 `IntakeQueue.register` 换成令牌，发 `fde-native-drop`；网页按坐标判断落在哪个投递区 | 网页里的拖放高亮仍用 DOM 事件 |
| 确认面板 | 实现 Core 定义的 `ConsentPresenter`、`CapturePromptPresenter` | B0 先把旧的 `NSAlert` 原样搬到 `Shell/LegacyPresenters.swift` |
| 听写 | 对聚焦的输入框发系统的"开始听写"动作；文字直接进草稿 | 系统听写关闭时隐藏胶囊 |

## 7. 数据和状态

- HTTP 用 TanStack Query，查询键集中在 `packages/workbench`。
- 原生事件统一用 `useNativeEvent`：按 `seq` 丢弃旧事件，发现跳号时调用对应的快照或读取接口补齐，再更新查询缓存。
- 回执、采集状态这类全局状态用一个小的外部仓库（`useSyncExternalStore`），不再引入状态库。
- 浏览器本地存储只放界面偏好；令牌、会话、消息、项目内容不进本地存储（现有边界检查保持）。

## 8. 风险

| 风险 | 对策 |
|---|---|
| 过渡期两套界面并存，又变成拼凑 | 新壳只用 `atelier.css`；旧界面冻结只修缺陷；F6 有明确的删除清单 |
| 后端合同晚到 | 先按合同用 `src/dev` 的示例数据开发并标"示例"；不在真实流程里伪装成功 |
| 卡片墙数据量大时卡顿 | 卡片墙用 CSS 多列；列表视图做虚拟滚动 |
| 动效过多 | 只有采集胶囊持续动；其余只跟状态，统一用方向的弹簧曲线 |
| 原型在 Chrome 里看，Mac 内嵌页是 Safari 内核 | F0 补锚点定位和输入框长高的回退；每个阶段在 macOS 15 的应用里截图验收，不只看 Chrome |

## 9. 状态

| 阶段 | 状态 | 分支 / PR | 备注 |
|---|---|---|---|
| F0 | 已完成，待 macOS 15 真机验收 | `claude/frontend-f0-foundation` | 新界面空壳在开关后面（默认关）；CI 的 `web`、`backend` 通过 |
| F1 | 未开始 | | |
| F2 | 未开始 | | 依赖 B2、B3 |
| F3 | 未开始 | | 依赖 B1 |
| F4 | 未开始 | | 依赖 B1、B4、B5 |
| F5 | 未开始 | | 依赖 B6 |
| F6 | 未开始 | | |

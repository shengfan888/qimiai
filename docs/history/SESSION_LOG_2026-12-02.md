# FDE Workbench 开发推进与联调实录（2026-11-30 ~ 2026-12-02）

- **会话窗口 ID**：`9873c67b-b3f4-4d4d-b43f-7920018e1a1a`（接续上游规划窗口 `da18568d-d18e-4635-a8c1-42bc45fff08d`）
- **基线提交**：`56d5b12`（`chore: initial commit of FDE workbench`）
- **目标版本**：`FDE Workbench 0.7.0`（Build `8`，Mac 开发包迭代 `v1` → `v6`）
- **核心成果**：全栈完成底层并发与原生底座止血加固（F01–F14）、植入 `tidings-rss` 情报雷达、落地百度开源离线 OCR（RapidOCR / PP-OCR ONNX）、完成新版暖色灵动前端与第一性原理极简交互重构、打通 Mac 桌面端 Swift↔Web 全链路联调、实现 5 大本机 CLI 模型/推理强度实时同步与缺失 CLI 后台自动安装，并通过全量后端集成测试（112/112）、Swift 单测（17/17）及 Mac 桌面端冒烟校验（16/16）。

---

## 一、完整对话与执行时间线（用户原话 ↔ 执行记录）

### 1. 连通性探测与接续上游方案全栈落地（2026-11-30 ~ 2026-12-01）

- **用户原话**：
  1. `只回复1，不要思考`（2026-11-30 09:57Z）
  2. `去看下窗口：da18568d-d18e-4635-a8c1-42bc45fff08d 的聊天内容，持续完成执行推进`（2026-12-01 14:52Z）
  3. `继续执行`（2026-12-01 18:03Z）
- **执行记录**：
  - 读取上游会话记录并完整接续 **Step 1（底座止血加固）→ Step 2（情报雷达后端）→ Step 3（全新活泼轻量化前端）→ Step 4（合同导出、三端构建与核心单测）**：
  - **F01 并发幂等死锁根治**：重构 `apps/api/fde/core/api.py` 与 `apps/api/fde/execution/routes.py`，将同步 DB 事务开关移入 `run_in_threadpool`（禁止在 asyncio 事件循环中跨 `await` 持锁），设置 `SET LOCAL lock_timeout = '5000ms'` 并改用非阻塞 `pg_try_advisory_xact_lock`（并发同键返回 `409 idempotency_in_flight` + `Retry-After: 1`），补写 `tests/test_idempotency_concurrency.py`。
  - **F04「先干活、后归项目」**：新增 `POST /v1/agent-sessions/{session_id}/assign` 原子重归属接口（`session_service.py` / `session_routes.py` / `turn_routes.py`），联动私人候选产物归属，并同步更新 Mac 侧 `ConversationTurnSync.swift` 与 `ConversationSyncTests.swift`。
  - **F03 本机安装身份与网络设备身份拆分**：在 `DesktopModel.swift`、`LocalConversations.swift`、`LocalMaterials.swift`、`ConversationSnapshotSync.swift` 落地稳定 `fde.installationID` 与无损迁移，确保账号重登不丢失本机历史。
  - **F02 / F05 / F06 / F07 / F13**：在 `LocalMaterialSync.swift` 区分可重试错误（`401/408/425/429`、`idempotency_in_flight`、`transaction_conflict`）与永久阻断、以 `.sortedKeys` 固化原始 `wireBytes`；在 `ForegroundCaptureHost.swift` / `CaptureController.swift` 中将录制停止时的合成转后台、单轨掉帧记录 `Gap` 不中断整场录制；在 `DesktopChatAdapter.swift` / `StructuredCLI.swift` 中对超长输出自动落盘本机原件并显式标注截断。
  - **情报雷达后端（`apps/api/fde/radar/` + `infra/migrations/versions/014_radar.py`）**：植入 `tidings-rss` 14 大类目录、`Top 200` 与精选源包、OPML 导入、RSS/Atom/JSON Feed 解析与 HTML 净化、SSRF 拦截、ETag/Last-Modified 增量抓取、源健康度退避降级（`healthy → degraded → dead`）与一键剪藏入库；在 `.importlinter` 注册领域边界并补齐 `tests/test_radar.py`。
  - **新版暖色灵动前端（`apps/web/src/studio/` + `packages/ui/styles/lively.css`）**：落地 `StudioShell.tsx`、`TodayFocus.tsx`、`RadarView.tsx`、`ZeroModalAgentStudio.tsx`、`theme.ts`，更新 OpenAPI（243 操作 / 234 JSON 响应）与 TypeScript/Swift 合同，并完成 Web / Portal / Desktop 三端生产构建。

---

### 2. 百度开源 OCR 可行性评估与 Step 4 深度能力落地（2026-12-02 02:26Z）

- **用户原话**：
  > `可以继续，百度开源的那个社区好评的ocr可以用么`
- **执行记录**：
  - 给出明确评估：**完全适用且高度契合 FDE 私有化场景**（Apache-2.0 协议、客户机密零外发、零按页模型费、中文混排与复杂版面精度高），并设计两档轻量接入架构：默认本地 CPU 秒跑的 **`rapidocr`**（PP-OCR 官方权重 ONNX 化，免引入数 GB 完整 PaddlePaddle）与可选高精版面服务 **`paddleocr_http`**（对接独立 `PP-StructureV3 / PaddleOCR-VL` 容器）。
  - **F10 PaddleOCR / RapidOCR 适配器与页级断点续跑**：新增 `apps/api/fde/ingestion/ocr_adapter.py`、配置项 `apps/api/fde/core/config.py`，并在 `ingestion/models.py` 与 `ingestion/service.py` 新增 `OcrPageCheckpoint`（多页 PDF 每完成一页独立提交检查点，中断重试复用已识别页）。
  - **F09 项目限定搜索补齐私人关联资料**：修复 `assets/service.py` 与 `search/service.py` 的 `search_visibility_query(..., project_id=...)`，纳入通过 `AssetAssociation` 关联到该项目的私人资料且严守 `owner_id` 隔离。
  - **F11 语义搜索块级精准定位**：在 `search/models.py` 与 `search/service.py` 为 `SemanticVector` 新增 `ordinal` 字段并按 `SearchEntry.ordinal == SemanticVector.ordinal` 精确召回对应页码/段落，新增迁移 `infra/migrations/versions/015_ocr_checkpoints_and_chunk_vectors.py`。
  - **F14 Mac 并行 Agent Git Worktree 严格隔离**：新增 `WorktreeManager.swift` 与 `WorktreeManagerTests.swift`，在 `.fde/worktrees/<sessionID>` 自动创建独立分支与工作树，写入 `.git/info/exclude` 不污染仓库状态，非 Git 目录严格报错绝不静默回退共享主目录。

---

### 3. 离线中文 OCR 实测、Docker 真实库迁移与全量集成验证（2026-12-02 02:33Z）

- **用户原话**：
  > `按照你说的持续推进`
- **执行记录**：
  - **离线 OCR 实测**：在 `pyproject.toml` 新增可选依赖组 `ocr`（`rapidocr==3.10.0`、`onnxruntime==1.32.0`、`pillow==13.0.0`），在完全断网沙箱中对 5 行中英文+金额合成合同图实测，2.34 秒零错字识别；**实测捕获并修复** RapidOCR 3.x 返回 NumPy `ndarray` 在 `or []` 触发真值歧义的 Bug（改为 `_to_list()` 显式判空），补入 `tests/test_ocr_adapter.py`。
  - **真实 PostgreSQL + MinIO 迁移与全量测试**：启动 `infra/compose.yaml` 本地栈，升级全部迁移并修复实测发现的 3 个问题：
    1. `015` 迁移 revision ID 超出 Alembic `VARCHAR(32)` 限制 → 缩短为 `015_ocr_and_chunk_vectors`；
    2. `search/models.py` 补齐 `ix_search_semantic_vectors_version_ordinal` 索引声明，并在 `search/service.py` `reindex()` 修复仅拷贝单条 chunk 向量的缺陷；
    3. `radar/service.py` `clip_entry_to_material()` 重复剪藏至同一项目改为去重复用。
  - 新增真实数据库集成测试 `tests/test_radar_db.py`，实跑 `uv run alembic check` 零漂移、`uv run pytest tests --ignore=tests/browser -v` **112/112 全绿**、`ruff check` 与 `lint-imports` **19/19 契约保持**。
  - 首次打包 `FDEWorkbench 0.7.0` 开发版 `.app` 并通过 `smoke-desktop.py` **16/16 全绿**。

---

### 4. Web 前端实时预览巡检与 Mac 原生 App 预览拉起（2026-12-02 03:07Z ~ 10:18Z）

- **用户原话**：
  1. `我先看看前端`（03:07Z）
  2. `我现在应该怎么预览app？`（07:59Z）
  3. `我要的是app的预览`（10:18Z）
- **执行记录**：
  - 启动本地后端（`127.0.0.1:8000`）、Keycloak（`127.0.0.1:8080`）与 Vite 前端（`localhost:5173`），通过内置浏览器自动登录并走查「今日焦点 → 情报雷达 → Agent 窗口 → 深浅色主题」。
  - 顺手修复 3 项前端巡检问题：消除 `packages/workbench/src/runtime.tsx` 中 `events:*` 与 `workspace:*` 的 React 重复 Key 报错；修复 `ZeroModalAgentStudio.tsx` 底部下拉框换行；加宽 `.studio-popover` 与情报雷达 2 列源包栅格。
  - 将最新前端同步打包进 Mac `.app` 并直接 `open` 拉起原生桌面窗口到用户桌面。

---

### 5. 深度自检与 Mac 桌面端 Swift↔Web 12 处断链全量联调（2026-12-02 14:54Z ~ 14:55Z）

- **用户原话**：
  1. `你自己联调一下，现在还有很多功能未完成`（14:54Z）
  2. `我说的是做的不好`（14:55Z）
- **执行记录**：
  - 逐行审计 Mac Swift 原生层与前端桥接，揪出并一次性根治 **12 处真实断链与体验硬伤**（打包为 `v2` 并实机冒烟拉起）：
    1. **修复 Agent 桥接全部 7 处协议错配**（`ZeroModalAgentStudio.tsx`）：`get`→`read`、`pickWorkspace`→`chooseWorkspace`、`discoverHistory`→`historyList`、`openHistory`→`historyOpen`、`list` 解包 `res.items`、`capabilities` 顶层读取、`create` 顶层读取且离线建会话不再误传云端 `personaID`；未选目录直接点发送时自动拉起原生目录选择。
    2. **打通右侧 4 合 1 抽屉真实能力**（`StudioShell.tsx`）：接入 `listFiles` / `readFile` 实时浏览工作区目录和代码正文；新增对话附件 `chooseFiles`、重命名 `rename`、归档 `archive`；「实时预览」与外链改走原生 `openBrowser`。
    3. **补齐 API 白名单与桌面路由**（`LocalWorkbenchBoundary.swift`、`DesktopModel.swift`、`Workbench.tsx`）：放行 `/v1/radar/*` 与 `POST /v1/agent-sessions/<id>/assign`；补齐 `/settings`、`/search`、`/jobs` 路由与 `nativeLogin` / `openSettings` / `openTerminal` / `openSync` 原生桥接；资料「继续编辑」打通悬浮随手记原位更新。
    4. **消除双重工具栏割裂感**（`DesktopViews.swift`）：主工作台隐藏重复的 SwiftUI 顶栏和旧版底部状态条。

---

### 6. 本机 CLI 模型与推理强度同步排查修复（2026-12-02 17:51Z）

- **用户原话**：
  > `为什么几个cli还是不能同步模型和推理强度？`
- **执行记录**：
  - 实测本机 5 个 CLI 的配置与探测链路，逐一定位并修复（打包为 `v3`）：
    - **Claude Code**：`~/.claude/settings.json` 将默认模型与强度写在 `modelSettings["claude-opus-5-5"].effortLevel = "xhigh"` 而非顶层字段 → 在 `LocalCLIConfiguration.swift` 补齐 `claude-user-settings` 的 `modelSettings` 解析，同步出 `claude-opus-5-5 / xhigh` 并并入下拉列表。
    - **Codex**：`LocalCLIOptions.launchEnvironment()` 剥离了代理与 XDG 环境变量，且 `model/list` 未包含已配置的 `gpt-6-astra` 与 `[desktop] enabled-reasoning-efforts` → 在 `LocalConversations.swift` 保留代理/XDG 环境变量、扩展本机常见 CLI PATH，在 `LocalCLICapabilities.swift` 与 `LocalCLIConfiguration.swift` 合并默认模型与桌面端推理档位（含 `ultra` / `persistent`）。
    - **DSH**：原代码写死 `canSelectModel`/`canSelectEffort = false` 且未读 `~/.dsh/settings.yaml` → 新增 `LocalCLIConfiguration.dsh()` 解析 YAML（修复 `- id:` 同缩进误判），同步 `deepseek-official/deepseek-flash / max` 及 `deepseek-exec` / `deepseek-review` 模型清单，并在 `DesktopChatAdapter.swift` 建会话后自动 `configure`。
    - **前端增强**：并行预加载 5 个 CLI 能力、已安装显示绿点、支持手动填写模型 ID 与会话内中场切换模型/强度。

---

### 7. 第一性原理极简交互重构（2026-12-02 18:04Z）

- **用户原话**（附截图：左上角 Mac 窗口四宫格下拉菜单 `⊞ v`）：
  > `随手记的功能去掉标题，只保留一个记录框可输入内容，可换行，command+回车，直接按回车就是保存，小窗口可以拖拽，要做的简单轻便。另外顶部的按钮 录音、录屏、随手记都要支持快捷键，同时录音和录屏的所有设置都移动到设置里，另外我不认为这个设计有什么用。还有然后整个顶部的菜单栏都要设置的是投递文件的拖拽目标区域，也就是去掉投递的功能按钮，而是所有文件能拖进顶部区域就算投递完成，一切都要简单实用少短平快，用第一性原理去设计，能折叠就不要展开，少说明多功能，执行完前面的要求仔细想想围绕这几个思想其他环节有没有需要优化调整的，从整体角度思考是否有需要对布局和交互重新规划的，有的话围绕这几个核心思想优化好直到全部完成`
- **执行记录**（打包为 `v4` 并通过 16/16 smoke）：
  1. **极简可拖拽随手记**（`StudioShell.tsx`、`lively.css`）：去掉标题框和说明文字，仅保留轻便输入区（首行自动作标题）；`Enter` 立即保存、`⌘+Enter` / `Shift+Enter` 光标处换行、`Esc` 收起；顶部把手支持全窗口自由拖拽停靠；项目归属折叠成小文件夹图标按需点选。
  2. **全局快捷键打通**（`Main.swift` + `StudioShell.tsx`）：录音 `⌥⌘R`、录屏 `⌥⌘S`、随手记 `⌥⌘N`、终端 `⌘T`，原生菜单与 WebView 焦点双向生效。
  3. **录音/录屏设置全迁入「设置」，顶部原地一键开录**（`DesktopModel.swift`、`DesktopViews.swift`）：默认麦克风/屏幕/系统声音/摄像头/系统授权与录制历史持久化到 `UserDefaults`（`fde.capture.*`）并集中到设置页；顶栏点击或快捷键直接原地开录，顶部胶囊实时变身声波控制条（`重点 / 暂停 / 停止`）。
  4. **彻底删除截图所指的无用左上角四宫格菜单（`⊞ v`）与重复原生工具栏**（`DesktopViews.swift`）：主工作台保持单层极简视野，仅子页顶部显示极简 `← 返回工作台`。
  5. **移除「投递」按钮 → 整个顶部栏变为隐形拖放投递区**（`StudioShell.tsx`、`Workbench.tsx`）：任意文件拖入顶部栏即整条高亮，松手瞬间投递入库。
  6. **全局第一性原理收敛**：
     - **Agent 窗口**：删除占半屏的 6 张大角色卡片，收敛成输入框上方一排紧凑色标胶囊，角色提示词默认折叠，首屏直接给输入框 + 近期会话；
     - **今日焦点 & 侧边栏**：砍掉教程式副标题与长篇空态文案，情报脉冲 / 等我处理 / 近期资料 / 项目 / 近期对话全部支持一键折叠；
     - **设置页**：后台 Agent、Vibe42、宿主配置、录制历史全部折叠进 `DisclosureGroup`。

---

### 8. 安装 Antigravity / Pi CLI、后台自动安装引擎与反重力模型实时同步根治（2026-12-02 18:05Z ~ 20:28Z）

- **用户原话**：
  1. `反重力和pi都安装好，这个软件的设计要考虑么有这些cli的时候能在后台自动安装`（18:05Z）
  2. `为什么反重力还是不能选模型呢`（2026-12-03 01:08Z / 01:14Z）
- **执行记录**：
  - **本机安装两大 CLI**：通过官方脚本安装 `agy`（`v1.5.22`，`/Users/zj/.local/bin/agy`）与 `@earendil-works/pi-coding-agent`（`pi v1.7.0`，`/Users/zj/.local/bin/pi`），本机 5 大 CLI 全部齐备。
  - **新增原生后台自动安装引擎（`CLIInstaller.swift`）**：内置 5 个 CLI 官方安装命令，按序、幂等、后台异步执行；`DesktopModel.swift` 启动延迟 2 秒自动静默补齐缺失 CLI（可在设置页 `CLI 引擎与自动安装` 开关或手动触发）；通过 `StructuredCLI.swift`（`installCLI` / `installStatus`）与 `fde-cli-changed` 事件联动 `ZeroModalAgentStudio.tsx` 在未安装引擎处提供「后台安装」/「安装中…」并在装完自动刷新模型列表。
  - **根治 Antigravity 不能选模型的真实根因**：
    - 原因 1：提问时窗口仍为 `v4` 旧包；
    - 原因 2（**关键发现**）：实测 `agy models` 在管道（非 TTY）模式下输出为**单个制表符 `\t`** 分隔（`gemini-4-neon-high\tGemini 4 Neon (High)`），而非终端 TTY 下的多空格，导致初版 `\s{2,}` 正则跳过了全部 20 个模型。
    - 修复：`LocalCLICapabilities.swift` 改为 `(?:\t+|\s{2,})`，冷启动超时放宽至 15 秒，并将 `Thread.sleep` 替换为 `Task.sleep` 消除全部 Swift 6 并发警告；同步在 `LocalWorkbenchTests.swift` 补齐 `\t` 与多空格双格式单测。
  - 打包 **`FDEWorkbench-0.7.0-v6`**，通过 Swift 17/17 单测（零警告）与 `smoke-desktop.py` 16/16 冒烟，自动替换旧窗口拉起 `v6`（实时下拉列出 Antigravity 20 个模型 + 5 档推理强度）。

---

### 9. 会话总结归档与远端推送（2026-12-03 01:30Z）

- **用户原话**：
  > `把这个窗口的聊天记录（我说的话和你的执行记录）仔细总结一下放到仓库然后推送到远端`
- **执行记录**：
  - 从本会话完整日志提取全部用户原话与执行记录，整理沉淀为本文档 [docs/history/SESSION_LOG_2026-12-02.md](SESSION_LOG_2026-12-02.md)，并将本窗口全部已验证代码与本总结文档提交推送至 `origin/main`。

---

## 二、本会话沉淀的核心产品与设计准则（第一性原理）

以下准则由用户在实战体验中明确提出并已在当前桌面端全面贯彻，供后续迭代直接遵循：

1. **简单实用、短平快**：高频操作（录音 `⌥⌘R`、录屏 `⌥⌘S`、随手记 `⌥⌘N`、拖放文件投递）一步直达，不跳多余中间页。
2. **能折叠就不要展开**：角色提示词、列表区块、录制历史、低频技术配置默认折叠（`DisclosureGroup` / 折叠栏），首屏留给真正干活的输入区与上下文。
3. **少说明、多功能**：砍掉教程式副标题、冗长空态提示和无用装饰性下拉菜单（如已移除的 `⊞ v` 四宫格菜单），用直觉交互和轻提示替代大段文案。
4. **环境自愈、开箱即用**：软件默认假设用户本机可能缺少部分 CLI 引擎，启动时在后台静默补齐并在就绪后无感刷新能力，无需用户自己查文档装依赖。

---

## 三、关键踩坑与根因复盘

| # | 现象 | 根因 | 修复位置 |
| --- | --- | --- | --- |
| 1 | 并发同幂等键可能阻塞事件循环/死锁 | 同步 DB 事务在 asyncio 协程中跨 `await` 持阻塞锁 | `apps/api/fde/core/api.py`, `apps/api/fde/execution/routes.py` |
| 2 | RapidOCR 3.x 运行时抛 `ValueError` | `boxes`/`scores` 返回 NumPy `ndarray`，`or []` 触发真值歧义 | `apps/api/fde/ingestion/ocr_adapter.py` |
| 3 | Postgres 执行 015 迁移报字段超长 | `alembic_version.version_num` 默认限 32 字符 | `infra/migrations/versions/015_ocr_checkpoints_and_chunk_vectors.py` |
| 4 | 重建索引后分块向量只剩一条 | `reindex()` 拷贝旧向量未按 `ordinal` 保留全部分块 | `apps/api/fde/search/service.py`, `apps/api/fde/search/models.py` |
| 5 | Mac Agent 面板建会话/选目录/历史全部失效 | 前端与 Swift 桥接存在 7 处 op 名与解包结构错配，且离线误传云端 `personaID` | `apps/web/src/studio/ZeroModalAgentStudio.tsx` |
| 6 | Mac 桌面端进情报雷达被本地代理拒绝 | `LocalWorkbenchBoundary.swift` 白名单漏放 `/v1/radar/*` 与 `/assign` | `apps/mac/Sources/WorkbenchCore/LocalWorkbenchBoundary.swift` |
| 7 | Claude / Codex / DSH 模型与强度不同步 | Claude `modelSettings` 漏读、Codex 代理环境被剥离且缺默认模型合并、DSH 未读 `~/.dsh/settings.yaml` | `LocalCLIConfiguration.swift`, `LocalConversations.swift`, `LocalCLICapabilities.swift` |
| 8 | Antigravity 已安装但下拉仍无模型 | `agy models` 在管道（非 TTY）下输出单 `\t` 分隔列，`\s{2,}` 全部跳过 | `apps/mac/Sources/WorkbenchCore/LocalCLICapabilities.swift` |

---

## 四、全量验证汇总

| 验证项 | 命令 / 范围 | 结果 |
| --- | --- | --- |
| 离线中文 OCR 实测 | `rapidocr==3.10.0` + `PP-OCRv6_*_small.onnx`（完全断网） | **通过**（2.34s，5 行中英文与金额零错字） |
| 数据库迁移与 Schema 漂移检查 | `uv run alembic upgrade head && uv run alembic check` | **通过**（升级至 `015_ocr_and_chunk_vectors`，零漂移） |
| 后端全量集成测试 | `uv run pytest tests --ignore=tests/browser -v` | **112/112 通过** |
| 代码规范与领域架构边界 | `uv run ruff check apps/api tests tools` & `uv run lint-imports` | **通过**（19/19 架构契约保持） |
| OpenAPI / TypeScript / Swift 合同 | `uv run python tools/export_contracts.py --check --check-typescript` | **通过**（243 操作 / 234 JSON 响应完全一致） |
| 前端边界检查与三端构建 | `npm run check:boundaries && npm run build && npm run prepare:desktop` | **通过**（Web / Portal / Desktop + Mac 内嵌资源同步） |
| Mac Swift 单元测试 | `LocalWorkbenchTests` / `LocalCLICapabilitiesTests` / `WorktreeManagerTests` / `ConversationSyncTests` / `StructuredCLITests` | **全部通过**（最终 17/17 能力/边界用例零警告） |
| Mac 桌面端原生冒烟测试 | `python3 apps/mac/Scripts/smoke-desktop.py .../FDEWorkbench-0.7.0-v6/FDEWorkbench.app` | **16/16 通过**（`passed: true`） |

---

## 五、当前边界与后续待办

- **Pi Agent 模型目录**：`pi v1.7.0` 已装至本机，手动模型 ID 与 `off–max` 思考强度已可用；如需 `pi --list-models` 自动列出提供商模型目录，在终端执行一次 `pi` 并输入 `/login` 完成提供商登录即可。
- **正式签名分发与线上发布**：Apple Developer ID 签名/公证、生产环境 OIDC/MFA 配置以及远程服务器部署待后续按需单独授权推进。

# 后端开发计划（GPT 执行）

> 先读 `ARCHITECTURE.md`、`CONTRACTS.md`。本文每个工作包写清：目标、为什么（要求编号和代码证据）、改哪些文件、合同、验收、注意事项。
> 证据行号基于 main `2ab551c`，2026-12-03 复核。动手前用 `git grep` 再确认一次，行号可能已移动。
> 要求编号 A1–F3 见 `docs/history/OPTIMIZATION_PLAN_2026-12-03.md`；界面落点见 `docs/product/FEATURE_MAP.md`。

## 0. 顺序与并行

```
B0 基线与拆分（先做，阻塞其他包）
 ├─ B1 采集与投递 ─────────→ 前端 F1（投递回执）、F3（采集）
 ├─ B2 会话目录与长会话 ───→ 前端 F1（侧栏目录）、F2（会话）
 ├─ B3 CLI 真实配置 ───────→ 前端 F2（配置胶囊）、F6（设置 · CLI）
 ├─ B4 身份与组织 ─────────→ 前端 F4（归项目）
 ├─ B5 雷达、OCR、搜索 ────→ 前端 F4（雷达、⌘K）
 ├─ B6 项目闭环接口 ───────→ 前端 F5（项目、门户）
 └─ B7 运维与安全（接入真实客户资料前必须完成）
```

- B1、B2、B3 可以并行，但 B2 和 B3 都会改 `Bridge/AgentSessionBridge.swift`，同一时间只让一个分支改这个文件。
- B4、B5、B6 以云端为主，可以和 B1–B3 并行。
- 每个包都可以拆成几个小 PR，每个 PR 都要能单独通过 CI。

## 1. 写 WorkbenchCore 的约定

- **服务化**：每块能力一个服务（`IntakeQueue`、`NoteStore`、`CaptureService`、`AgentSessionService`、`CLICapabilityService`、`ConsentStore`、`WorktreeService`……），对外是 Swift protocol 加实现，不引用 SwiftUI。
- **需要界面的地方用"呈现者"协议**：例如 `ConsentPresenter`（首次授权确认）、`CapturePromptPresenter`（归项目提示）。协议在 Core 里定义，由 Shell（Claude）实现。Core 不弹 `NSAlert`。
- **事件**：服务通过 `BridgeEventSink` 发事件，每类事件一个递增的 `seq`。Bridge 处理器负责把事件发给所有窗口。
- **持久化**：一律进 `DurableStore`（SQLite）。任何"重启后要恢复"的状态（回执、草稿、提示认领、授权）都不能只放内存。
- **处理器只翻译**：`Bridge/*.swift` 只做"桥上的参数 ↔ 服务调用 ↔ 返回结构"，不写业务判断。

## B0 基线、拆分与合同落地

**目标**：CI 三项全绿；引擎逻辑离开界面层；原生桥合同变成可校验的文件。完成后前后端才能各改各的文件、互不冲突。

**为什么**：E2；最近一次 CI（run 47012953938）`mac-core` 卡在依赖解析：`swift-openapi-runtime 1.13.4` 要求 Swift 6.2，而 `apps/mac/Package.swift:1` 是 tools 6.0。`DesktopChatAdapter.swift`（会话、进程、角色注入、授权弹窗都在里面）和 `DesktopModel.swift` 同时含界面和引擎代码，不拆开两个人一定会改到同一个文件。

| 编号 | 文件 | 改什么 |
|---|---|---|
| B0.1 | `apps/mac/Package.swift`、`.github/workflows/backend.yml` 的 `mac-core` | 二选一：给 `mac-core` 换成带 Swift 6.2 的 Xcode；或把 `swift-openapi-runtime` 锁到仍支持 tools 6.0 的版本。本机 `swift build` 也要通过 |
| B0.2 | `WorkbenchDesktop/DesktopChatAdapter.swift` → `WorkbenchDesktop/Bridge/AgentSessionBridge.swift` ＋ `WorkbenchCore/Agent/AgentSessionService.swift` | 会话存储、CLI 进程、事件解析、角色注入（现 `:382-417`）搬进 Core；处理器只剩翻译 |
| B0.3 | `WorkbenchDesktop/DesktopWorkbenchAdapter.swift` → `Bridge/WorkbenchBridge.swift` ＋ Core 服务 | 同上 |
| B0.4 | `LocalWorkbenchSurface.swift` 里的消息分发与回复（约 `:72-86`） | 搬到 `Bridge/BridgeTransport.swift`；`LocalWorkbenchSurface.swift` 只留 WKWebView 的创建和导航限制（之后归 Claude） |
| B0.5 | `DesktopModel.swift` | 引擎状态（采集状态、提示认领 `:391`/`:637`、窗口与会话的对应关系）搬进 Core；剩下的界面状态留在原文件，之后归 Claude |
| B0.6 | `DesktopChatAdapter.swift:364`（新建会话确认）、`:529`（DSH 工具请求确认）的 `NSAlert` | **原样搬**到 `WorkbenchDesktop/Shell/LegacyPresenters.swift`，通过呈现者协议调用，行为暂时不变。这个文件建好后归 Claude，F2 替换 |
| B0.7 | `contracts/bridge/v1/*.schema.json`（新建）、`tools/export_bridge_contracts.py`（新建）→ `contracts/typescript/bridge.d.ts` | 把 `CONTRACTS.md` 第 6 节"现有"的操作和事件全部写成结构；加 v1.1 的 `errorCode`、`retryable`、`bootstrap.bridgeVersion`、`bootstrap.capabilities`；Swift 测试用样例逐个校验 |
| B0.8 | `.importlinter` | 给 `fde.materials`、`fde.personas` 加"只通过 service 访问其他域"的规则；所有规则的禁止清单补上 `fde.radar.models`、`fde.personas.models`、`fde.materials.models` |
| B0.9 | `tools/export_contracts.py` | `--check` 同时检查桥合同生成物是否最新 |

**验收**

- CI 的 `backend`、`web`、`mac-core` 全绿。`backend` 里浏览器检查的选择器问题由 Claude 在 F0 修（`tools/frontend/prepare-browser.mjs`），你不改它；如果 F0 还没合并，在状态表注明。
- 手动走一遍，行为和拆分前一致：打开应用、录一段音再停止、在会话里发一条消息、导入一个文件、打开管理分区。
- `git grep -n "NSAlert" apps/mac/Sources/WorkbenchCore apps/mac/Sources/WorkbenchDesktop/Bridge` 为空。

**注意**：B0 只搬家、不改行为。任何行为修正放到后面的包，便于出问题时定位。

### B0 执行记录（2026-12-03）

- [x] Windows 合同检查可执行；文档解析缺少 `resource` 时明确不可用，保留原件，不降级隔离。
- [x] B0.8：21 条域边界检查通过。`materials` 是聚合服务，实际没有 `materials.models`，不创建占位模型；所有真实模型域均纳入约束。
- [ ] B0.1：CI 指定 Xcode 26.2，并增加 `swift build`；ARM 运行器因容量不足未启动，改用同工具链的 `macos-15-intel`，待结果。
- [x] B0.2–B0.4、B0.6：会话和资料业务进入 Core，原生弹窗原样移入 LegacyPresenters，桥只转发与编码。
- [ ] B0.5：提示认领和采集归属持久化已进入 Core；其余采集与窗口状态继续拆分。
- [x] B0.7、B0.9：51 个现有操作、13 个事件的 JSON Schema 与 TypeScript 声明；生成检查覆盖 Swift 操作白名单，保留旧响应字段和事件名。
- 本机已通过 ruff、lint-imports、API/桥合同与 234 个 TypeScript 返回结构检查、6 个 Python 针对性用例、前端构建。首轮 CI 47267649097 的 backend（含数据库和浏览器）、web 通过；Swift 新增用例与拆分仍待 Mac CI。未进行 Mac 真机录制、CLI、导入和管理分区手动验收。

## B1 采集与投递

**目标**：在任何地方采集，每样东西都有真实回执，不丢、不重复。

**为什么**：A1、A2、A4、A5。顶栏投递在文件还没存时就提示成功（前端 `StudioShell.tsx:353`，后端没有逐个回执可用）；投递经过桥传字节，`LocalWorkbenchBoundary.swift:56` 限 20 个文件（前端 `materials.tsx:14` 另限 10 MB）；归项目提示在 `DesktopModel.swift:391` 处理，Agent 窗口一律返回未认领（`:637`），状态只在内存。

| 编号 | 文件 | 改什么 |
|---|---|---|
| B1.1 | `WorkbenchCore/Intake/IntakeQueue.swift`（新建） | 持久队列：每个文件一条记录和一张回执；按 `FileHandle` 分块流式复制，不整份读进内存；没有全局"忙"锁，多批可以排队；`register(urls:) -> [FileToken]` 给 Shell 用（拖入和文件选择）；重试按 `operationID` 幂等；同步完成后推进到 `synced` |
| B1.2 | `Bridge/WorkbenchBridge.swift` | 新操作 `intakeEnqueue`、`intakeRetry`、`intakeList`；事件 `fde-intake-changed`；`agentSession.chooseFiles` 返回 `FileToken[]`；`importFiles` 保留并标记弃用 |
| B1.3 | `WorkbenchCore/Notes/NoteStore.swift`（新建） | `noteSave` 写入 `LocalMaterials`（类型为随手记）并返回回执；草稿按 `draftID` 每次落盘；同一草稿被另一窗口改时发 `fde-note-draft-changed` |
| B1.4 | `CaptureController.swift`、`Recording.swift` → `CaptureService` | `CaptureSnapshot` 成为唯一状态来源（字段见合同 5.5），带 `seq`；状态变化发 `fde-capture-changed`，录制时以最多每秒 10 次发 `fde-capture-level`；新增 `captureResume`；`captureMark` 落盘后才返回；`captureStop` 封存完成才返回 `savedLocal` 回执 |
| B1.5 | 提示认领 | 从 `DesktopModel` 搬进 Core 并持久化：每次录制（`captureID`）只有发起窗口第一次认领返回 `true`；发起窗口已关闭则不再提示，资料留在"待整理"；重启后不重复提示 |
| B1.6 | `materialsList` | 增加 `cursor`、`limit`、`filter`（`inbox`、类型、项目），返回 `Page<Material>` |
| B1.7 | 云端上传 | 确认现有上传接口对同一个 `Idempotency-Key` 返回同一结果、断点续传可用；不满足就补 |

**验收**

- 往标题栏一次拖 25 个文件（其中一个 500 MB）：每个文件都走到 `synced` 或 `failed` 并写明原因；中途退出再打开，`intakeList` 能恢复回执列表，未完成的继续。
- 连续两次 `captureStop`、两个窗口同时认领：只有一次 `claimed: true`。
- `CaptureSnapshot.seq` 单调递增；暂停期间 `activeDurationMs` 不增长。
- 针对性测试：队列顺序、重试幂等、重启恢复、认领只成功一次、草稿落盘。

## B2 会话目录与长会话

**目标**：侧栏能看到全部会话；长会话一直能用；授权只问一次。

**为什么**：B2、B3、B5、B7、B11。`DesktopChatAdapter.swift:375` 单个会话超过 4 MB 就拒绝继续，`:127` 导入历史也有 4 MB 上限；`:364` 每次新建会话都弹确认，违背"默认完全访问"；`:529` DSH 每次请求工具都弹系统对话框；长消息只存截断预览（`LocalConversations.swift`）。

| 编号 | 文件 | 改什么 |
|---|---|---|
| B2.1 | `LocalConversations.swift` → 分段存储 | 目录（摘要索引）和正文分开：`DurableStore` 存 `SessionSummary`；正文按段（例如每段 256 KB）存文件，按 `seq` 定位；工具的完整输出先落盘，显示用截断版并标 `truncated`；去掉 `:127`、`:375` 的 4 MB 上限；`:436` 的协议缓冲区上限保留为"单条消息上限"，超出时明确报 `tooLarge` |
| B2.2 | `Bridge/AgentSessionBridge.swift` | `list`（`cursor`、`q`、`projectID`、`archived`、`pinned`）、`groups`、`read`（`beforeCursor`、`afterSeq`）、`readFull`、`anchors`；`fde-agent-changed` 带 `seq`、`kind` |
| B2.3 | `WorkbenchCore/Agent/ConsentStore.swift`（新建） | 去掉新建会话时的确认框；没有授权时 `create`/`send` 返回 `needsConsent`；`requestConsent` 通过 `ConsentPresenter` 请 Shell 弹一次原生确认，同意后按"CLI ＋ 工作区的真实路径"记住；新增 `consentList`、`consentRevoke` 供设置页撤销。网页不能直接写授权 |
| B2.4 | DSH 工具请求（`:529`） | 不再弹系统对话框：变成会话里的一条带 `permission` 的消息（会话状态 `waitingForYou`），用 `respondPermission` 回答；窗口关掉再开，待回答的请求还在；超时标 `expired` |
| B2.5 | 草稿 | `draftGet`、`draftPut`，键为会话 ID 或 `new:<projectID>`，含附件引用，落盘 |
| B2.6 | 置顶、改名、归档 | `pin` 新增；`rename`、`archive` 带修订号（B4 之后统一走 `organize`） |
| B2.7 | CLI 已有的历史 | `historyList` 的结果并入目录，`origin: 'imported'`，按工具的会话 ID 去重；只读或可恢复由 `can` 字段说明 |
| B2.8 | 云端 `GET /v1/agent-sessions` | 增加 `cursor`、`limit`、`q`、`project_id`、`archived`，给 Web 只读目录和管理分区用 |

**验收**

- 造 500 个会话：`groups` 的计数正确；每组分页加载；`q` 能搜到标题和最近消息。
- 一个 20 MB 的会话能打开，首屏只读最后一页；往上翻能一直加载到第一条；`anchors` 能跳到还没加载的消息。
- 同一个 CLI ＋ 工作区只确认一次，重启后仍记得；在设置里撤销后再次需要确认。
- DSH 的工具请求出现在会话里，关窗重开后还能回答。
- 针对性测试：分段读写和 `seq` 连续性、旧格式会话的迁移、授权按真实路径匹配（符号链接、大小写）。

## B3 CLI 真实配置

**目标**：界面上的模型、强度、权限和 CLI 实际用的一致；读不到就说读不到。

**为什么**：B1、B4、B10。反重力没配置时把模型列表第一项当默认（`LocalCLICapabilities.swift:83-84`）；Codex 配置里任何一处多行数组都会让整份读取失败（`LocalCLIConfiguration.swift:326` 起的 `scalarTOML`）；改模型、强度失败被吞掉（`DesktopChatAdapter.swift:202`、`:205` 的 `try?`）；DSH 结构化会话直接报不兼容（`StructuredCLI.swift:39-40`）；安装器等进程结束后才读输出（`CLIInstaller.swift:170-171`），输出多时会卡住。

| 编号 | 文件 | 改什么 |
|---|---|---|
| B3.1 | `CLICapabilityService`（由 `LocalCLICapabilities.swift` 改造） | 输出合同 5.4 的 `ToolCapability`：安装状态、版本、模型及来源、强度、权限模式、默认值（`ConfigValue` 带 `sourcePath`）、支持项、`problems` |
| B3.2 | Claude | 解析 stream-json 第一条 `system`/`init` 事件里的 `model`、`permissionMode`，写成这一轮的 `EffectiveConfig`（`source: 'cli-report'`） |
| B3.3 | Codex | 实际值 = 命令行参数 > profile > `config.toml`；配置读取改为宽容：只取需要的键，读不懂的段落跳过并写进 `problems`，不再整份放弃 |
| B3.4 | 反重力 | 没有设置文件时默认值 `source: 'unknown'`，不拿第一项充数 |
| B3.5 | `configure` | 失败必须返回错误码，界面才能提示 |
| B3.6 | DSH | 通过 ACP 接通（`DSHACP.swift`），读 `configOptions` 的当前值；确实接不通时 `structured: 'terminalOnly'`，界面标"仅终端" |
| B3.7 | `CLIInstaller.swift` | 同时读 stdout 和 stderr，逐行用 `fde-cli-install-output` 推送；安装状态细分为 `installing`、`installed`、`needsLogin`、`ready`、`failed` |
| B3.8 | 角色注入 | 保持现有方案（Claude 用 `--append-system-prompt`，Codex 用 `-c`，每轮注入）；反重力和 Pi 能检测到上下文压缩时在压缩后重新注入，检测不到时每 20 轮附一次不超过 300 字的职能锚点；会话详情返回角色名和版本 |
| B3.9 | `turns` 操作 | 按轮返回 `EffectiveConfig` |

**验收**

- 五个 CLI 各开一个会话：界面显示的模型、强度与 CLI 自己的回报一致（截图或日志为证）。
- 修改 `~/.codex/config.toml` 后收到 `fde-cli-changed`，新会话跟随新值。
- 一份含多行数组的 Codex 配置能读出模型和强度，并在 `problems` 里说明跳过了什么。
- 删除反重力的设置文件：默认模型显示"跟随 CLI"，不显示某个具体模型。
- 安装一个输出很多的 CLI 不再卡住或误报超时。

## B4 身份与组织

**目标**：重新登录后会话照常同步；先工作、后归项目不冲突；多个 Agent 改同一个仓库互不覆盖。

**为什么**：C3、A6、B12。每次原生登录都新建设备（`apps/api/fde/identity/routes.py:158-176`），而会话只接受原设备写入（`session_service.py:43`）；同步运行状态时会覆盖标题、项目等组织属性（`execution/session_routes.py`、`session_service.py`）；私人产物归项目时会报冲突（`assets/service.py`、`execution/artifact_routes.py`）；工作树的分支名只取 ID 前 12 位（`WorktreeManager.swift:36-37`），同一毫秒创建会撞，而且没有任何启动路径调用它。

| 编号 | 文件 | 改什么 |
|---|---|---|
| B4.1 | Mac `NativeLogin.swift`、`NativeLoginSession.swift`；云端 `identity` | 第一次登录生成安装密钥（钥匙串，P-256），登记公钥；重登时用签名证明，服务端为同一设备轮换凭据，旧凭据作废；已有设备平滑迁移 |
| B4.2 | 组织命令 | 合同 5.6：本机先应用并返回回执，再同步到云端 `POST /v1/organization/commands`；组织属性和运行状态分开存修订号，运行同步不覆盖组织属性 |
| B4.3 | 产物归项目 | 只加关联，不改可见范围，不报冲突 |
| B4.4 | `WorktreeManager.swift` ＋ 会话启动路径 | 分支名用完整 ID 或"时间＋随机后缀"，创建前检查已有分支；新建会话选了"独立工作树"时真正调用；关窗、归档、停止都不删除目录；会话详情返回分支和路径 |

**验收**：无项目会话产出文件 → 归到项目 → 退出登录再登录 → 继续对话，云端副本仍在更新（设备 ID 不变）；两个会话同时用独立工作树改同一个仓库，互不覆盖；同时改同一会话标题的两个窗口，后到的收到 `conflict` 和当前值。

## B5 雷达、OCR、搜索

**目标**：雷达和资料智能名副其实；能搜到、能定位。

**为什么**：D1、A7。`radar/service.py:283-300` 每次只刷新前 30 个源，第 31 个以后永远不更新；抓取在接口请求里同步执行，跟随重定向前不校验目标；`:456` 所谓"3 句速读"是截取前 180 字；`:465` "双语对照"是把原文再贴一遍；`:504` 专题按信源分类。OCR 逐页结果在删除、撤权时没有一起清理；处理结果没有逐块向量。

| 编号 | 文件 | 改什么 |
|---|---|---|
| B5.1 | `radar/service.py`、`processing/maintenance.py` | 刷新改成后台作业：先筛出到期的源，再公平轮转；关闭自动跟随重定向，每一跳都校验（只允许 http/https，拒绝内网和本机地址，最多 5 跳）；记录每个源上次成功时间和失败原因 |
| B5.2 | `radar/service.py:442-470`、`:504` | 条目增加 `summary_kind: 'excerpt' \| 'ai_summary'`；在接入模型网关前只返回 `excerpt`；翻译只有经过模型网关才返回；"专题"改名为"按信源"，或改成真正的主题聚类 |
| B5.3 | `ingestion/service.py`、`search/service.py` | 删除或撤权时同时删除 OCR 逐页结果和索引；真实处理任务逐块生成向量 |
| B5.4 | `GET /v1/search/objects` | 跨项目、需求、任务、资料、会话的统一搜索，按权限过滤 |

**验收**：订阅 40 个源，一段时间后每个源都更新过；只在 PDF 第二页出现的内容能搜到并定位到第二页；删掉的资料搜不到；条目的 `summary_kind` 与实际生成方式一致。

## B6 项目闭环接口

**目标**：项目一页和门户需要的数据一次拿到；从会议录音到客户验收全程只用界面完成。

| 编号 | 改什么 |
|---|---|
| B6.1 | `GET /v1/projects/{id}/overview`：项目、健康度、里程碑、最新项目更新、各分区数量和"下一步" |
| B6.2 | 项目更新：健康度（进展正常、有风险、已延误、已完成）、正文、"发布给客户"；客户可见预览，返回与门户相同的结构 |
| B6.3 | （可选）`GET /v1/me/overview`：继续、待整理、等我处理 |
| B6.4 | 沿"录音资料 → 需求确认 → 任务 → Agent 成果 → 固定交付 → 客户验收"逐步检查接口，补齐缺口，列在状态表里 |

**验收**：用接口脚本走完上面整条链路一次。

## B7 运维与安全

| 编号 | 改什么 |
|---|---|
| B7.1 | 东京环境的演示账号 admin、user 不再使用 123456；生产环境禁用演示账号 |
| B7.2 | 管理分区要求管理员二次验证（TOTP）；管理员密码门在服务端校验并限速 |
| B7.3 | 备份与恢复写进 `docs/operations/RUNBOOK.md`，做一次恢复演练并记录结果 |

**验收**：接入真实客户资料前三项都完成；演练记录写明日期和结果。

## 不能退化的后端能力

改动任何一包，都不能破坏这些已有能力：统一的 CSRF、`Idempotency-Key`、`If-Match` 层；后台作业租约和重试；文件版本不可变；固定交付和客户投影（客户只看到发布的内容）；审计记录；权限失效时清理缓存；角色注入的现有行为；原生桥现有操作的参数和返回（只加不改）。

## 状态

| 包 | 状态 | 分支 / PR | 备注 |
|---|---|---|---|
| B0 | 进行中 | gpt/backend-b0-foundation | 基于 F0；平台检查及域边界通过，工具链与桥合同继续验证 |
| B1 | 未开始 | | |
| B2 | 未开始 | | |
| B3 | 未开始 | | |
| B4 | 未开始 | | |
| B5 | 未开始 | | |
| B6 | 未开始 | | |
| B7 | 未开始 | | |

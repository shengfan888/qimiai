# 文档索引

## 先读哪份

| 你是 | 按顺序读 |
|---|---|
| 想了解全貌 | `product/PRODUCT.md` → `product/FEATURE_MAP.md` → `../DESIGN.md` → `design/prototype/index.html`（浏览器打开） |
| GPT（后端） | `../AGENTS.md` → `engineering/ARCHITECTURE.md` → `engineering/CONTRACTS.md` → `engineering/BACKEND_PLAN.md` |
| Claude（前端） | `../CLAUDE.md` → `../DESIGN.md` → `product/FEATURE_MAP.md` → `engineering/FRONTEND_PLAN.md` → `engineering/CONTRACTS.md` |

文档之间说法不一致时，以这个顺序为准：`DESIGN.md`、`engineering/CONTRACTS.md` → 两份计划 → `engineering/` 里的参考文档 → `history/`。

## 目录

| 目录 | 放什么 | 文件 |
|---|---|---|
| `product/` | 做什么、给谁、功能在哪 | `PRODUCT.md`、`FEATURE_MAP.md`、`source/`（2026-11-28 的两份定稿 Word） |
| `design/` | 设计原型 | `prototype/index.html`（直接引用 `packages/ui/styles` 的真实样式；在仓库根目录运行 `python3 -m http.server 4791`，打开 `http://localhost:4791/docs/design/prototype/`） |
| `engineering/` | 怎么做 | 主文档：`ARCHITECTURE.md`、`CONTRACTS.md`、`BACKEND_PLAN.md`、`FRONTEND_PLAN.md`。参考：`BACKEND_INTERFACES.md`、`MAC_SUPPORT.md`、`AGENT_WORKSPACE.md`、`NATIVE_SESSION_HISTORY.md`、`DSH_ACP.md` |
| `operations/` | 运行和验证 | `RUNBOOK.md`、`VALIDATION.md`、`EXTERNAL_REQUIREMENTS.md` |
| `history/` | 过去的记录，只读 | `IMPLEMENTATION.md`、`SESSION_LOG_2026-12-02.md`、`OPTIMIZATION_PLAN_2026-12-03.md`（要求总账 A1–F3）、`DESIGN_2026-11-29.md`（旧界面约定） |
| `adr/` | 重大取舍的决策记录 | 暂无 |

其他位置的文档：根目录 `README.md`（启动方式）、`DESIGN.md`、`AGENTS.md`、`CLAUDE.md`；`apps/mac/DEVELOPMENT_CHECKPOINT.md`；`infra/preview/README.md`；`apps/api/fde/*/README.md`（各业务域说明）。

## 分工

**GPT 写后端，Claude 写前端。** 两边只通过 `engineering/CONTRACTS.md` 说话，不改对方的文件。完整的文件归属表见 `engineering/ARCHITECTURE.md` 第 2 节。

## 进度

| 工作 | 负责人 | 状态 | 说明 |
|---|---|---|---|
| 设计语言、产品文档、合同草案、两份计划、文档重整、关键界面原型 | Claude | 已完成（2026-12-03） | `atelier.css`、`app.css` 已接入新界面（F0 起由设置里的"使用新界面"开关打开，默认关）。原型 `design/prototype/index.html` 要用本地服务器打开（直接双击读不到样式），方法见上面"目录"表的 `design/` 一行 |
| B0 基线、拆分与合同落地 | GPT | 进行中 | `gpt/backend-b0-foundation`，基于 F0 `b7d4731`；51 个操作和 13 个事件的桥合同已落地，会话、资料服务及提示认领进入 Core；6 个本机针对性用例和构建通过。首轮 CI 47267649097 的 backend、web 通过；Mac 因 ARM 运行器容量未启动，切换 Intel ＋ Xcode 26.2 重验。其余采集状态拆分和真机验收未完成 |
| B1 采集与投递 | GPT | 未开始 | |
| B2 会话目录与长会话 | GPT | 未开始 | |
| B3 CLI 真实配置 | GPT | 未开始 | |
| B4 身份与组织 | GPT | 未开始 | |
| B5 雷达、OCR、搜索 | GPT | 未开始 | |
| B6 项目闭环接口 | GPT | 未开始 | |
| B7 运维与安全 | GPT | 未开始 | 接入真实客户资料前必须完成 |
| F0 地基 | Claude | 已完成；CI 的 `web`、`backend` 通过，待 macOS 15 真机验收 | 分支 `claude/frontend-f0-foundation`。设置里有"使用新界面"开关（默认关）：打开是新界面的空壳，关上旧界面照旧；`npm run check:shell` 在 Chrome 里验过开关、Safari 18 回退和切回。另修了旧项目页的两个缺陷："发布进度给客户"入口丢了（接回为"里程碑与客户进度"分区）；同一项目里换网址时停在旧分区 |
| F1 壳 | Claude | 未开始 | |
| F2 会话与输入框 | Claude | 未开始 | 依赖 B2、B3 |
| F3 Mac 采集 | Claude | 未开始 | 依赖 B1 |
| F4 资料、雷达、搜索 | Claude | 未开始 | 依赖 B1、B4、B5 |
| F5 项目与门户 | Claude | 未开始 | 依赖 B6 |
| F6 设置、管理、收尾 | Claude | 未开始 | |

每批结束：GPT 把后端部署到东京体验环境；Claude 打一个能安装的 Mac 包。CI 三项全绿才算"可以交给你体验"。

## 待对方处理

需要对方配合时在这里加一行，不要直接改对方的文件。

| 日期 | 提出 | 需要谁 | 什么 | 合同位置 | 状态 |
|---|---|---|---|---|---|
| 2026-12-03 | Claude | GPT | B0：落地 `contracts/bridge/v1`，桥合同升到 v1.1（错误码、版本握手） | `CONTRACTS.md` 第 3、6 节 | 已实现，待 Mac CI；现有操作和回包名称兼容，暂不宣告后续计划中的能力 |
| 2026-12-03 | GPT | Claude | F0：修 `tools/frontend/prepare-browser.mjs` 的选择器，让 `backend` 任务里的浏览器检查恢复 | — | 已完成：F0 分支 CI 运行 47264880947 里浏览器检查全部通过（业务流程 1 项 ＋ 其余 8 项） |

## 遗留问题去向

现有的问题全部归到了某个工作包，没有"以后再说"的。证据行号见 `engineering/BACKEND_PLAN.md` 和 `engineering/FRONTEND_PLAN.md`。

| 问题 | 负责人 | 工作包 |
|---|---|---|
| CI 红：Mac 依赖要求 Swift 6.2（B0，仍红）；浏览器检查选择器漂移（F0 已修，CI 通过） | GPT ＋ Claude | B0 ＋ F0 |
| `tools/frontend/check-desktop.mjs`（旧 Mac 界面的本地检查，不在 CI）和改版后的旧界面对不上：首页已不是"我的工作"，"写资料"等入口已变 | Claude | F1：改成检查新壳的同一条流程 |
| 界面代码和引擎代码混在 `DesktopChatAdapter.swift`、`DesktopModel.swift` | GPT | B0 |
| 原生桥没有成文合同、错误只有一句话 | GPT | B0 |
| `materials`、`personas` 两个域没有导入规则 | GPT | B0 |
| 快捷键不是全局的；开始录制会激活主窗口 | Claude | F3 |
| 随手记不是独立小窗，草稿只在内存 | Claude ＋ GPT | F3 ＋ B1 |
| 投递没存就报成功；20 个文件、10 MB 限制；忙时丢弃；Web 拖入被丢 | Claude ＋ GPT | F1 ＋ B1 |
| 多窗口各算各的录制状态；归项目提示只在内存 | GPT ＋ Claude | B1 ＋ F3 |
| 侧栏只显示 7 条会话 | Claude ＋ GPT | F1 ＋ B2 |
| 窗口状态只在内存，重开不恢复 | Claude | F1 |
| 每次新建会话都弹确认；DSH 每次工具请求都弹系统框 | GPT ＋ Claude | B2 ＋ F2 |
| 单个会话 4 MB 上限；长消息只存截断 | GPT | B2 |
| 反重力把第一个模型当默认；Codex 配置有多行数组就整份失败；改模型失败被吞；界面不显示实际模型 | GPT ＋ Claude | B3 ＋ F2 |
| DSH 结构化会话不可用 | GPT | B3 |
| 安装器输出多时卡住 | GPT | B3 |
| 文件夹不能拖入；预览是弹层；浏览器语音接口在 Mac 内嵌页不可用 | Claude | F2 |
| 重新登录就新建设备，旧会话副本不再更新 | GPT | B4 |
| 先采集后归项目会冲突或被旧值写回；私人产物归项目报冲突 | GPT | B4 |
| 工作树没接上；分支名会撞 | GPT | B4 |
| 雷达只刷新前 30 个源；"速读"是截取；"双语"是重复原文；重定向不校验 | GPT | B5 |
| OCR 逐页结果删除、撤权时没清理；没有逐块向量 | GPT | B5 |
| 两套样式叠加、新旧页面并存、Mac 入口引用 Web 源码、超大文件 | Claude | F0–F6 |
| 演示口令 123456；管理员没有二次验证；没有恢复演练 | GPT | B7 |
| 东京环境停在 11/30 的版本 | GPT | 每批部署 |

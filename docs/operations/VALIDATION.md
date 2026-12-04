# 验证记录

## 2026-11-30：反重力架构后端与 Mac 底座

东京后端已发布 `20261130-backend-ace8758a88eb`，源清单 SHA256 `ace8758a88eb8d703ef0a13731c0000b1bb7503d222aaed41c5960bf26bdb665`（156 文件），镜像 `sha256:b6675439c747eeae23b97b5d281e07910e7b12ee5cf7013abcadf01fd328f1eb`，数据库 `013_native_login`。精确候选、有限范围独立复核及部署回执在 `.local/deploy-architecture-20261130-final/`。Mac 源候选清单在 `.local/mac-architecture-20261130/source-manifest.json`；打包与实际运行证据另外记录，不用构建代替真实录制或账号调用。

| 命令或实际步骤 | 结果与限制 |
| --- | --- |
| 隔离 PostgreSQL 上 `pytest tests/test_materials.py tests/test_capture_inbox.py tests/test_personas_briefs.py tests/test_agent_turns_artifacts.py tests/test_agent_sessions.py -q` | 22 项中 21 通过，1 项把内部入口拒收门户 Cookie 的 401 误写为 403。修正断言与复核发现的资料类型筛选后，`tests/test_materials.py` 5 项全部通过；中间一次重测因新增模型先于 013 迁移落盘而 setup 失败，保留记录。最终日志 `.local/architecture-materials-final-20261130.log`，exit 0 |
| 独立隔离库 `uv run pytest tests/test_native_login.py tests/test_admin_reauthentication.py -q` | 30 项通过，exit 0。覆盖原生 PKCE、签名 OIDC fixture、一次性兑换及管理员边界；不是实际系统登录窗口/生产身份提供方验收 |
| `pytest tests/test_agent_turns_artifacts.py::test_incremental_history_exceeds_snapshot_limit_with_bounded_pages -q` | exit 0；112 条、超过旧 8 MiB 限额的历史按批写入，分页读取，旧无 limit 详情仍返回全部 112 条，避免旧网页静默截断。日志 `.local/architecture-history-compat-20261130.log` |
| 受影响 Python 路径 `ruff check`；`PYTHONPATH=apps/api .venv/bin/lint-imports`；`tools/export_contracts.py --check --check-typescript` | 均 exit 0；18 条导入合同保留，229 个操作、220 个 JSON 成功响应。生成 TypeScript 与 Swift schema 输入一致 |
| `zsh apps/mac/Scripts/test.sh --filter 'RecordingPlaybackTests\|LocalCaptureBoundaryTests'` | 最终 exit 0，9 项通过；合成媒体、前台采集边界、连续可播放导出。未使用实际麦克风/屏幕。首次直接脚本执行权限不足，后续一次 Swift exclusivity 编译问题修正后通过 |
| `FDE_TEST_DSH_METADATA=1 zsh apps/mac/Scripts/test.sh --filter 'NativeLoginTests\|ConversationSyncTests\|LocalCloudBoundaryTests\|SessionContextTests\|DSHACPTests\|StructuredCLITests\|LocalMaterialAdoptionTests\|LocalWorkbenchTests'` | `.local/architecture-mac-20261130-4.log`：34 项中 31 通过、3 项 context 失败，exit 1。此前三次分别因巨大元数据表达式、测试宏、可选闭包三元表达式编译失败，日志均保留。DSH 安装版仅真实 initialize，不创建会话或发 prompt |
| `zsh apps/mac/Scripts/test.sh --filter 'SessionContextTests'` | 修复 Foundation 保留 macOS `/var` 别名导致 O_NOFOLLOW 拒绝后，5 项全部通过，exit 0。包括 worktree 排除、用户反忽略规则、逃逸链接、上下文 digest 与 MEMORY 保留；`.local/architecture-context-20261130-final.log`。其余先前通过场景未重复 |
| `zsh apps/mac/Scripts/test.sh --filter 'NativeSessionHistoryTests\|ConversationSyncTests\|StructuredCLITests\|LocalWorkbenchTests'` | 最终 exit 0，24 项/5 套件通过；`.local/architecture-history-mac-20261130.log`。含 6 组合成 Claude 文件/Codex RPC 检查，导入历史旧 namespace 隔离、默认不上传、显式启停、幂等增量、现有桥与目录兼容；Core/Desktop/Agent 编译通过。未读取用户真实历史、模型或凭据 |
| 只读独立原生复核 | 修复 DSH 权限缓存与保存配置不一致、过期能力查询打断新连接两类问题；复核后的 DSH 接线、历史桥与导入存储增量无剩余阻断。范围不包括审查者本人实现的 DSH 核心；后者由 Owner 阅读并以合成协议检查覆盖。不是整个 Mac 工程的独立审查 |
| 带东京 Web/API/文件主机配置执行 `zsh apps/mac/Scripts/package-app.sh development /Users/code/qimiai/apps/mac/dist/FDEWorkbench-0.6.0-native-core` | exit 0，0.6.0/build 7；165 个源输入打包前后摘要未变，源清单 `f0121c2cb4959d17d6b44a8612835139ce8b16d2756929431782805385df6058`。65 个随包前端文件与 0.5.1 一致；版本、回调 scheme、媒体用途说明及东京地址检查通过，未签名/公证/安装 |
| `python3 apps/mac/Scripts/smoke-desktop.py /Users/code/qimiai/apps/mac/dist/FDEWorkbench-0.6.0-native-core/FDEWorkbench.app` | exit 0，真实 WebKit/PTY 的 15 个合成检查通过；采用独立临时状态和本机 fixture，无凭据写入或真实采集。`.local/mac-architecture-20261130/smoke-report.json`；不关闭用户旧进程 |
| 锁内执行 `.local/mac-architecture-20261130/publish.sh`，HTTPS metadata GET / ZIP HEAD | 发布 exit 0，服务器 ZIP SHA 与本机一致；公开回执 200、application/zip、8521771 字节。ZIP SHA256 `a2d1489aec67398afba230c054d5236dd06eab8fead4aa4670ad092e0ed2f3aa`。只新增版本化下载文件，后端 current、进程、数据库与旧文件未改变；回执 `published-receipt.json` |
| 东京 `deploy.sh`、runtime/public 验证 | 均 exit 0；迁移至 013，6 个应用服务使用新镜像、零重启、无 OOM，10 个 Compose 服务运行；回查时原 2 个身份、1 个项目保留。Web/portal 首页与旧下载未改变。数据库备份非空且 `pg_restore --list` 可读，未执行恢复演练 |

公网新接口在无身份时按预期返回 401/422。应用内部 `/health/ready` 返回真实 JSON；公网 `/health/ready` 和 `/openapi.json` 仍由现有 Nginx 返回 SPA HTML，不能当公开健康/schema 接口。首次公网检查误假定 OpenAPI 为 JSON 而解析失败，修正检查目标后通过，未因此改服务器路由。

发布兼容边界：首次增量会话写入/旧快照提升后，旧 010 API 不能重新接收写入，必须前向修复或先明确协调数据。已提升的会话若由旧 Mac 再提交整包快照，新服务端返回 `409 agent_incremental_required`，不能把旧包启动成功当同步兼容。Mac 的外部 CLI 导入数据使用旧客户端不扫描的 namespace，防止旧版忽略新同步开关而上传。实际 TCC、私有 Keychain 写入、系统账号登录、五家模型执行和正式签名后台未由合成检查替代；外部条件见 [EXTERNAL_REQUIREMENTS.md](EXTERNAL_REQUIREMENTS.md)。

## 2026-11-30：0.5.1 模型与推理强度修复

候选 `apps/mac/dist/FDEWorkbench-0.5.1-model-settings/FDEWorkbench.app`（0.5.1/build 6），来源清单 213 文件，SHA-256 `3acc17b7324f88e59ce26c1e43d7c58e3b719547c3a5b33b25b087085f02d7ea`。ZIP 为 `6922d736df62e5ff797c058643fef3e13a4f84e5f8816304120a813716231aef`，7366087 字节。材料集中 `.local/model-options-20261130/`。

| 命令或实际步骤 | 实际结果与限制 |
| --- | --- |
| 在 `apps/mac` 执行 `FDE_TEST_INSTALLED_CLI=1 zsh Scripts/test.sh --filter 'LocalCLICapabilitiesTests\|LocalWorkbenchTests\|StructuredCLITests'` | 最终 **exit 0，20 个检查/4 个套件通过**。配置层级、软链接、坏配置/大小边界、白名单、会话参数及 DSH 明确拒绝覆盖。真实 Swift Codex 最小只读握手 2.273 秒，model=`gpt-6-astra`、effort=`max`、目录 6 项；未建会话或调用模型 |
| `npm run typecheck`、`npm run build:desktop` | 最终均 **exit 0**；保留原有大 chunk 提示。只构建受影响的桌面资源，未重跑管理登录、采集或后端历史套件 |
| `node /Users/zj/.agents/skills/frontend-taste/scripts/check.mjs apps/web/src/AgentWorkspace.tsx apps/web/src/agent-config.ts` | **exit 0，2 文件，0 错误/0 警告**；其后只补模型 ID 的明确无障碍标签，未改样式 |
| `node .local/model-options-20261130/check-options.mjs` | 最终 **exit 0**。真实生产桌面 bundle 配合确定的原生夹具，验证模型/强度选择与精确 bridge 载荷、自定义 ID、重新读取不丢选择、保存/重开、恢复继承、模型专属无推理选项、DSH 禁止创建和 390px 无横向溢出；无模型或云端调用 |
| `node tools/frontend/prepare-desktop.mjs`；带东京三项配置的 `zsh apps/mac/Scripts/package-app.sh development /Users/code/qimiai/apps/mac/dist/FDEWorkbench-0.5.1-model-settings` | 均 **exit 0**；原生与后台二进制构建通过。桌面二进制 SHA-256 `606d9223f4684b9f4c3d5eebca1a942d464d0799bb5796d261807b03a9a14db3`；仍是未签名开发包 |
| CUA 实际原生窗口检查 | 旧窗口无会话/任务后关闭，再打开 0.5.1；Claude 模型菜单出现稳定别名与手动 ID，强度控件启用。Codex 实际显示 gpt-6-astra/max 及 GPT-6-Astra/Sol/Luna、GPT-5.6-Sol/Terra/Luna 六项；仅查看未发送模型任务。一次键盘菜单操作关闭了新建弹窗，未取得原生选择值证据；重新打开核对目录。实际选择/保存的精确载荷证据来自上一行 DOM 联调，不把它称为真实供应商调用 |
| 既有东京部署锁内发布版本化 ZIP/JSON，随后 HTTPS 回读 | 发布 **exit 0**，服务端 ZIP SHA 与本机一致；只新增下载文件，current 仍为 `20261130-6d1963942065`，不改已有发布元数据、服务进程、Nginx、数据库或凭据。外部 HTTP/长度回执为 `published-receipt.json`。发布类型 A，数据格式兼容，可直接使用旧包回退 |

失败单列：直接 `swift test` 因 CLT 的 Testing 框架搜索路径失败，改用仓库脚本；第一次仓库脚本中的假 CLI fixture 未接受 JSONEncoder 转义的 `config\/read`，修正 fixture 后通过。第一次 UI 检查定位模型 ID 失败，因为辅助说明也成为标签名称；补明确 aria-label/aria-describedby 并重建后通过，失败日志保留为 `ui-check-initial-failure.log`。没有改生产行为绕过失败检查。

DSH 本机 `0.1.5-rc.2` 的 headless startup parser 已只读验证：原结构化参数均 unknown option，`-` 也不是 stdin。故现有通道已阻断错误启动，终端和历史保留；ACP 适配仍是开发缺口，不能归类为缺账号。Pi/Antigravity 未安装，未做真实模型调用或签名采集。

## 2026-11-30：本地工作区、独立管理中心与东京发布

最终候选 `20261130-6d1963942065`，源清单 SHA-256 `6d1963942065c4d725bba3b07c89d0b3a0014cd3ca19e53089380e13ea91fc85`，共 583 个冻结文件。应用镜像 ID `sha256:f7426cf5e44e4327a865cea4b1576ba42b0b4c74adf4e9bdf483b9e45b9951c7`，数据库 `010_agent_sessions`。发布材料与真实运行回执在 `.local/deploy-local-first-20261130/`。下面是不同阶段的必要检查，不将重叠检查累加为一次全套验收。

| 命令或实际范围 | 结果与边界 |
| --- | --- |
| `pytest` 定向执行 `tests/test_admin_reauthentication.py`、`tests/test_agent_sessions.py`、`tests/test_agent_history.py`，随后受影响的大快照单项复验及 `tests/test_business.py` 的 2 个相关场景 | 首次组合 26 通过、1 失败：8 MiB 会话快照被全局 2 MiB 中间件拦截。修正仅快照路由的上限后，该项通过。最终分段覆盖 22 个管理员认证、4 个会话副本、1 个既有历史、2 个业务/遥测场景，共 29 个不同场景；不宣称一次组合全通过 |
| 受影响路径 `ruff check`；`tools/export_contracts.py --check --check-typescript` | 最终 **exit 0**；导入排序首次失败已修正；合同 202 个操作/194 个 JSON 成功响应，生成 TypeScript/Swift 输入一致 |
| API 冻结候选独立复核 | 132/132 文件摘要匹配，清单 SHA `0877b3ed78ea1dc7a1c53199f6112970be76a5030635254b252234fb8bdfd161`；无阻塞项。独立复核只覆盖 root 实现的会话 API 及相关边界，审查者自己的管理员代码由 root 另行复核 |
| 前端类型检查、Web/门户/桌面构建、边界与 frontend-taste 检查 | 均通过；样式检查 11 文件、0 错误/0 警告。资料离线保存/重开、模型强度继承、管理镜像 hash 与过期、390px 布局通过 DOM 夹具检查。最终采集弹窗修改后仅重建受影响 Web/桌面并检查归属流程，未重跑无关旧套件 |
| 原生组合及 `LocalCaptureBoundaryTests` 复验 | 初次组合 19 通过、1 因 URL 尾部斜杠的测试断言失败；仅规范化测试路径后，6 个采集边界检查通过，其余 14 个先前结果保留。不将首次组合写成全通过 |
| 在 `apps/mac` 执行 `zsh Scripts/test.sh --filter 'captureProjectChoiceCopiesOwnershipAndResumesLostAssignmentWithoutDuplicateUpload\|LocalWorkbenchTests\|StructuredCLITests'` | 最终变更后 **exit 0，12 项通过**。包括本地录制副本归属、丢回执重试不重复上传、账号/设备隔离、未映射账号录制不误导出；与先前原生检查存在重叠 |
| Mac 最终 development 打包；`python3 apps/mac/Scripts/smoke-desktop.py /Users/code/qimiai/apps/mac/dist/FDEWorkbench-0.5.0-local-workbench-final/FDEWorkbench.app` | 均 **exit 0**。真实 WebKit 最终 15 个检查通过：本地随包界面、匿名原生资料桥、离线保存/读取、远端无执行桥/凭据、PTY UTF-8/resize、剪贴板不被 OSC52 改写、Cookie 隔离与合成 PKCE。早期 smoke 对不存在的远端 handler 未使用可选链而失败，修正检查代码后通过 |
| `security find-identity -v -p codesigning`；实际原生可执行文件查找 | **0 个有效签名身份**。Claude/Codex/DSH 启动器存在；Antigravity `agy` / Pi `pi` 缺失。不是五家真实模型调用验收 |
| 冻结镜像构建、上传 SHA 校验、`deploy.sh`、状态核对后的 `resume-activation.sh` | 首次启动探针 exit 56 连接重置，回退旧应用；核对旧应用 ready、迁移 010、备份、镜像与指针后，仅恢复应用切换，最终 **exit 0**。没有重复迁移，也没有删除或恢复覆盖现有数据 |
| 数据库备份及 `pg_restore --list`；迁移/运行回查 | 备份非空、归档目录可读；迁移 008→009→010。最终 2 个身份、1 个项目和原 named volume 保留。六个应用服务使用新镜像、running、restarts=0、oom=false，十个 Compose 服务运行，`/health/ready` 返回 ready。没有做新版本备份恢复演练 |
| `node .local/deploy-local-first-20261130/verify-management.mjs` | **exit 0**，真实公网管理员 OIDC 登录与再次密码认证。锁定时管理接口 403、普通项目 200；解锁后管理页面、组织及私人会话历史 200；显式锁定后管理再次 403、项目仍 200。无 pageerror，`management-verification.json` 记录精确候选与空 errors |
| HTTPS `release.json` 与 Mac 下载读取 | 发布候选一致；ZIP HTTP 200、application/zip、7286634 字节，SHA-256 `a692314e1a29b300dab15a7fbd22d01f5c3b7eae5e39d0f6e340d9c55f3a1432`。Mac 版本 0.5.0、arm64、macOS 15+；开发包未签名/公证 |

实际发布副作用：初次 `docker compose run migrate` 因新发布目录的相对挂载路径变化而重建数据库容器，原 `fde-preview_database` 卷仍在，没有重新初始化账号/项目。后续手册要求依赖健康后使用 `run --no-deps --rm migrate`。初次探针回退保留数据库 010，成功恢复只切换应用；`deployment.log` 和 `activation.log` 分别保留失败与成功证据。Nginx 内部站点请求上限由 4m 调为 8m 以容纳快照，其他 API 仍由中间件限制 2 MiB，门户保持原上限。

正式签名后台录制、系统 TCC、Keychain/设备连接、五家实际账号执行、生产 MFA、真实邮件/模型质量和长时间/双机验收没有执行；不以合成检查或真实云端登录替代。此轮没有付费模型调用、真实音视频采集、系统服务安装、账号密码重置或全套旧测试重跑。完整外部条件见 [EXTERNAL_REQUIREMENTS.md](EXTERNAL_REQUIREMENTS.md)。

## 2026-11-29：采集优先与五工具轻量会话

有效候选：应用与 API 导出 `20261129-d40cf49ca2d2`；仅两处 Agent 页面布局收敛后的静态候选 `20261129-a75690839c7c`，重用同一 API 镜像。源清单、归档、日志及脱敏回执在 `.local/deploy-capture-20261129/`。没有执行未受影响的历史全套检查，没有调用真实模型、采集用户音视频或更改账号凭据。

| 命令或范围 | 实际结果与限制 |
| --- | --- |
| `uv run pytest tests/test_capture_inbox.py tests/test_sync_capture.py::test_capture_tracks_hash_confirmation_and_private_access` | **6 项通过**；归属保持私有、编辑与 revision、真实采集停止汇入 Inbox。最终 project_id 非空约束修改后，仅重跑相关 5 项，均通过 |
| `uv run pytest tests/test_agent_history.py` | **1 项通过**；仅当前执行者且仍有项目访问权限的历史可见，游标分页不越权 |
| 受影响 API 路径及测试的 ruff；相关 import 合同；`tools/export_contracts.py --check --check-typescript` | 均通过；3 条相关模块合同保持，196 个 OpenAPI 操作、189 个明确 JSON 响应，生成 TypeScript 与 SDK 输入一致 |
| `npm run check:boundaries`、`npm run build` | **exit 0**；最后两文件布局调整后再次构建 **exit 0**（`build-ui-refinement.log`），没有重复业务测试。保留现有大 chunk 提示 |
| frontend-taste `check.mjs`：采集 5 文件、Agent 3 文件；最终 Agent 两文件 | **0 错误、0 警告**；最后仅检查 `AgentWorkspace.tsx` 和 `.css`，不代表完整浏览器矩阵 |
| `zsh apps/mac/Scripts/test.sh --filter 'StructuredCLITests\|StructuredProcessTests'` | 3 个协议/历史检查、2 个进程组检查通过；1 个 cwd 夹具因 `/var` 和 `/private/var` 别名比较失败，**本次组合不是全通过** |
| `zsh apps/mac/Scripts/test.sh --filter StructuredProcessTests.separatePipesWorkingDirectoryAndStartupErrors` | 夹具用 `realpath` 获取真实路径后 **exit 0，1 项通过**；未修改运行行为来适配测试。日志 `mac-process-cwd-final.log` |
| `zsh apps/mac/Scripts/test.sh --filter 'concurrentAndLateRevocationCannotClearNewEnrollment\|agentTickAndRevocationStopAccountWithoutCredentialWrites'` | **exit 0，2 项通过**；并发/迟到撤权不会清理新账号，执行停用和凭据清理只发生一次。日志 `mac-account-final.log` |
| `zsh apps/mac/Scripts/package-app.sh development /Users/code/qimiai/apps/mac/dist/FDEWorkbench-0.4.0-capture-agent` | **exit 0**；最终主应用与嵌入 Agent 均构建。开发目录名不是包版本或正式签名证明；未安装/注册/公证 |
| Mac 桥接与账号切换独立复核 | 复核绑定 `.local/mac-agent-candidate.json`（清单 SHA `fa73e35c1fdb74962dcda67732ab43d1e8c370304a55e22c9a308254ad7315e1`）。两个发现已修复：迟到撤权误伤新连接、关闭身份门控后尚未刷盘的消息丢失；原审查者定向复核无剩余阻断。未独立审查其本人实现的进程封装，也未冒充真实 WebKit 换账号验收 |
| 冻结 API 镜像构建、上传校验、东京 `activate.sh` | 最终 **exit 0**；008 无迁移，应用镜像 ID `sha256:efccf47d2f90691c19c9ce44c9306bfae9f18f35393c8a75e37a9f5a4e67d1a1`，只替换应用服务与静态文件，不清理卷或重置账号 |
| 公网 `verify.mjs` / `verify-remainder.mjs`，按已写入回执续接 | 最终媒体段 **exit 0**。真实 UI/HTTPS API：四入口、私有文稿创建与继续编辑、归项目仍私有、文件导入、录音/录屏切页后停止并得到私有回执。只有媒体输入为合成振荡器/Canvas，MediaRecorder、分片、对象上传、commit 与 Inbox 均为真实路径 |
| `node .local/deploy-capture-20261129/verify-view.mjs` | 收敛前后均 **exit 0**：五框架选择、DSH 隐藏模型/强度、Pi 无伪造权限开关、Claude 默认完全访问、角色预设及 390px 无横向溢出。最终候选另确认可选说明默认收起、展开后可编辑、桌面提交按钮位于视口内，公网 release.json 与候选一致 |

最终静态切换 **exit 0**，只更新 Web 资源，未重启后端；回查 API ready、十个服务 running、重启计数 0、无 OOM。初次静态复制以 SSH 普通账号执行，创建目录即权限拒绝；核对旧 current 未变、新目录不存在后使用已有 sudo 权限完成。提前启动的页面读取因此落在旧版本，断言失败；新候选激活后才取得上表最终结果。两份失败日志保留在 `ui-refinement/`。

失败与中断：直接 `swift test` 首轮缺少 CLT Testing 搜索路径，之后使用仓库包装脚本；一次编译遇到源文件仍在改动，冻结后才得到上述结果。首轮部署健康探针遇到容器启动期间连接重置并自动回退，确认旧版本健康后改为有界 readiness 等待，第二次成功。

公网 UI 续接修正了测试定位器：React textarea 的 exact label 与真实 textbox 名称不一致、嵌套 Dialog 的同名按钮与父层遮挡。未重复已经完成的业务写入。一次合成录音停止后 20 秒内未见 Inbox 回执，保留失败日志；加入 MediaRecorder 与请求观测后，实际收到非空音频/视频块及所有 200 回执，两个媒体场景通过。第一次超时的原因没有足够证据断言，未据此修改生产采集逻辑或隐去失败。当前证据不覆盖真实设备权限、长录制、浏览器崩溃时未封存尾段或五家账号实际模型调用。

## 2026-11-29：东京体验部署

目标 `tokyo01`（43.165.184.16），来源为本地冻结导出 `b9445560b6abfc046aefc509e6c0e06c6651d768914d44af5df239a2dddafbc8`。只创建独立合成体验数据，未修改原有服务与卷，未运行完整历史测试。实际镜像 ID、配置摘要及归档摘要保存在 `.local/deploy-tokyo/release.json`，服务器副本位于当前发布目录。

| 命令或实际步骤 | 结果与边界 |
| --- | --- |
| 本地 `docker build --platform linux/amd64`：应用、原有解析器、`infra/preview/parser/Dockerfile` client/broker targets | **exit 0**。服务器只接收已构建归档；`sha256sum -c` 和加载后 image ID/架构一致。broker 归档按内容寻址共享应用层，仅传新增层，重组后镜像 ID 与本地一致 |
| 解析适配器定向检查与独立只读复核 | 实现者的 ruff、编译及 `python -W error::ResourceWarning infra/preview/parser/selfcheck.py` **4/4 通过**；复核最终 broker SHA `a8dbecdd5c76a19186b0f0888ed9013bf70c8cca6702bff8667d4465a71331f0`，无未关闭 P0/P1。复核只覆盖 7 个适配器文件，不冒充远端运行检查 |
| Compose `config --quiet`、`run --rm migrate`、仓库 `tools/bootstrap.py storage` | 修正 tmpfs YAML 字符串后 **exit 0**。真实查询 `alembic_version` 为 `008_device_sync_conflicts`，新桶启用版本化与临时上传生命周期 |
| API ready、broker 带凭据 health、`nginx -t` / reload | **exit 0**；新增入口使用有效 HTTPS，最后 Nginx 修改后两个静态发布摘要仍为预期候选。API/S3/IdP 仅宿主回环端口，数据库/broker 无发布端口，仅 broker 挂 Docker socket |
| 公网 HTTPS 入口检查 | 两个 `release.json` **200**、未登录 `/v1/auth/me` **401**、OIDC 发现 **200** 且 issuer 正确、身份 admin 路径 **404**、未签名对象访问 **403**；未关闭证书校验 |
| `node .local/deploy-tokyo/smoke.mjs login` | **exit 0**。真实 owner/customer OIDC 登录，页面身份正确、Secure/HttpOnly/SameSite=Lax cookie，未出现 pageerror；首位管理员按精确 issuer/subject bootstrap |
| `node .local/deploy-tokyo/smoke.mjs demo`，按持久回执续接 | 最终 **exit 0**：真实 UI 建组织/项目、发布进度、接受客户邀请、S3 分片上传与 SHA 校验、冻结并发布固定交付、客户可读原件预览。保留待验收状态供用户操作。客户身份有效，同时内部 API 返回 **401**；未出现 pageerror |
| 对新上传版本读取 `processing-results` | **200**，真实 parse 为 `succeeded`、`container_no_network`、`is_fixture=false`，5 个 spans，已采用；没有用模型或伪造解析结果 |
| 远端运行回查（UTC 14:13） | **exit 0**，10 个服务全部运行，实际 image ID 匹配、重启次数 0、无 OOM。上传校验/解析/临时清理及 5 类维护作业成功；实际解析子容器和 spool 均为空。回执为 `.local/deploy-tokyo/runtime-receipt.json` |

失败与修复分别记录：首次挂载配置中未加引号的 tmpfs 被 YAML 拆成两个值，迁移尚未启动即失败，修正后才执行；broker 首次凭据长度不满足适配器协议，更新两端私有配置后重建容器，最终零重启。独立审查指出被杀或非零退出的 Docker CLI 不能仅凭“容器不存在”判定清理完成，最终实现保守停止准入并完成定向检查。

浏览器首段在接受邀请后的页面重挂过程中失去尚未提交的交付表单，保存原始失败日志，按已落地回执恢复，没有重复项目/邀请写入。后续保护断言错误地只接受 403/404，而合同对内部路由要求独立内部 cookie、因此返回 401；核对实现并确认同一客户会话仍为 200 后修正夹具，最后仅重跑已有交付的读取与预览。日志和截图在 `.local/deploy-tokyo/`。

该证据不代表生产 MFA、实际模型/邮件、Vibe42、Mac 实机、长期可用性或灾难恢复已验收。原有本地验证和历史边界保留如下。

## 2026-11-29：完整前端与 Mac 界面

候选是当前未提交的工作区，最终合同 SHA-256 为 `221312c26950f0b0d2ed57c8af439138dbf08dde94b5abe0cc3d4e674dae871a`。只用本地合成资料与开发身份。下面的历史场景保留原范围，不累计宣称为一次全套验收。

| 命令或实际步骤 | 结果与边界 |
| --- | --- |
| `.venv/bin/pytest -q`（响应 DTO 收口时） | **exit 0，46 项通过**。该次早于验收回读和遥测增量；没有将它写成后续全部修改的组合结果 |
| `.venv/bin/pytest -q tests/test_business.py` | **exit 0，5 项通过**，含验收通过/退回快照、需求发布时间、设备遥测权限与汇总。之后 008 与 principal 守卫新增后，仅执行同文件 `-k device_telemetry_isolation_and_truthful_operations_status`，**exit 0，1 项通过**；包括错误身份读/写/缓存重放拒绝且无副作用 |
| UI 隔离库 `alembic upgrade head`、`alembic check` | 006/007/008 依次向前应用；最终 **exit 0，No new upgrade operations detected**，80 张领域表。未操作生产库 |
| 最终 `make check` | **exit 0**；ruff、18 条 import 合同、193 个操作/186 个 JSON 成功响应与事件合同一致 |
| `tools/export_contracts.py --check --check-typescript`、contracts generate/check | **exit 0**；186 个 JSON 响应字段探针及 TypeScript 生成检查通过。最终 Swift 检查重新消费同一合同 |
| `npm run check:boundaries && npm run build` | **exit 0**，严格 TypeScript、门户导入/存储边界与双构建通过；日志 `.local/frontend-build-final.log`。PDF 按需加载；保留大于 500KB chunk 及未来 Vite native loader 的提示，未抬阈值隐藏 |
| frontend-taste `check.mjs apps/web/src apps/portal/src packages/workbench/src packages/viewers/src` | **40 个文件，0 错误、0 警告**。不等同完整设备/浏览器视觉矩阵 |
| `node tools/frontend/prepare-browser.mjs` | 两个实际 Chrome 窗口分别完成本地 Keycloak OIDC 登录，认证 UI 可用；内部 fixture 管理员只在 `fde_test_ui*` 合成库初始化 |
| `FDE_E2E_LOCAL=1 npx playwright test tests/browser/workflow.spec.ts` | **1 passed，24.2 秒**。真实组织/项目→邀请→客户提交/澄清→需求团队与客户确认→任务合法状态→文件上传→冻结/发布→客户验收→双向讨论；客户内部接口拒绝 |
| `tests/browser/upload-preview.spec.ts` | 真实 S3/API 的批量失败后重试、文本不执行、位图 URL 释放 **3 项首次通过**；分片暂停刷新用例的 reload 夹具修正后，`--grep 分片暂停` **1 passed，8.5 秒**。没有为凑组合结果重跑另 3 项 |
| `playwright test tests/browser/pdf-media.spec.ts --workers=1` | **1 passed，16.9 秒**。实际 PDF Worker/第二页像素；合成 WAV 的 206/Content-Range、6 秒 metadata、3 秒 seek、播放推进和关闭后的媒体释放 |
| `FDE_E2E_LOCAL=1 npx playwright test tests/browser/session-boundaries.spec.ts`（最终修复后） | **1 passed，7.1 秒**。真实多标签 CSRF 轮换沿原键恢复、权限变化保留草稿、失效会话清除旧页面 |
| `playwright test tests/browser/account-boundary.spec.ts`，环境指定 UI 隔离库 | **1 passed，3.6 秒**。A 使用真实 OIDC fixture；B 是该隔离库显式建立的合成身份。换 cookie 后旧写被拒，CSRF 恢复遇身份条件失败清屏，B 偏好 revision 仍为 0；不是两个生产 IdP 账号验收 |
| `playwright test tests/browser/message-recovery.spec.ts --workers=1 --output=.local/message-recovery-results` | **1 passed，3.9 秒**。扣留真实成功回执→实际成员更新与 SSE 权限变化→固定原载荷和消息标识恢复→分页只出现一条消息。没有伪造成功 API 响应 |
| 最终 Mac 定向检查与开发包 | 两项新的只读报告门控/遥测检查 **2/2、exit 0**；生成 SDK 与打包通过，实际包 WebKit/PTY **10/10**，Agent 在 HTTP 503 遥测故障下继续后台工作且仅尝试一次。准确命令、二进制 hash 和日志见 [MAC_SUPPORT.md](../engineering/MAC_SUPPORT.md) |
| `.local/verify-native.mjs` 的真实 Agent 段 | 最终包 `fde-agent --run` 使用临时目录、零配对、临时设备凭据环境，真实 API 收到 revision 1；队列/冲突为 0，磁盘实测，无录制轨道；管理汇总为 current/online。Agent SIGTERM **exit 0**，临时设备已撤销。整个辅助脚本后续因 UI exact 选择器不匹配 summary 而 exit 1，未把脚本整体标为通过或重跑 Agent |
| `node .local/verify-read-models.mjs` | **exit 0**。管理页面展示前述实际遥测与撤销后状态；内部/门户真实读取迁移后的固定验收意见。截图和脱敏观测在 `.local/native-final/`，无设备 token |

真实 Agent 只在回环开发模式下运行，没有 Keychain 写入、服务注册、目录同步或采集。当前浏览器/API 保留在隔离 `fde_test_ui20261129`，开发端口 5173/5174/8000/8001；所有测试浏览器和此次 Agent 子进程已退出。

### 本轮发现和修复

独立只读复核指出两项 P1：跨标签换账号可能以新身份自动恢复旧写；已提交消息在权限重挂后可能生成新消息标识。现已分别用同请求的 principal 守卫、按身份保存的固定消息 attempt 修复，并完成上述实际故障回归。复核者重新检查两条边界后未发现确定 P0/P1；这是限定范围的复核，不是全仓发布审查。

真实浏览器发现并修复：权限事件迟到关闭新表单、任务表单允许非法跳转、空交付冻结缺少说明，以及 StrictMode cleanup 后音频 src 未恢复。媒体源的真实失败 trace 留在 `/var/folders/hy/cy6ptnwn3nj83wd8kp_r48r80000gp/T/fde-pdf-media-real-src-failure-dlcv2o_z/trace.zip`。

夹具故障另列：精确 label/文本多匹配、同 hash goto 未重载、原流程未提供交付文件、PDF 异步绘制采样、后台读比 CSRF 恢复更早发现换账号、空闲 SSE 首帧等待。按实际证据修正夹具，没有放宽业务断言。一次资源检查遇共享源文件 HMR 重载，按环境中断记录。旧失败产物在 `.local/browser-runs/`；SSE 夹具 trace 位于临时 `fde-message-recovery-initial-*` 目录。

### 没有据此宣称通过

远端 CI、新写 `make check-ui` 整体编排、生产部署、生产 MFA/真实模型/SMTP、真实 Vibe42 与成员差异/账期解析、Apple 签名/公证/登录项/TCC、双物理 Mac 与长录制、完整新版本恢复演练、P12 渠道及两周试点均未完成相应验收。CI 已接入独立 UI 库和真实浏览器入口；脚本语法、本地依赖环境覆盖检查通过，其组成场景分别有上述证据。

## 2026-11-28：后端与 Mac 非界面历史候选

对象是当前未提交的工作区。只使用本地合成数据；没有真实客户资料、付费模型调用、邮件发送、Keychain 写入或音视频采集。按改动影响合并执行一次后端组合检查，Mac 后续修复只运行相关场景。

| 检查及命令 | 实际结果与边界 |
| --- | --- |
| `uv run pytest -q --maxfail=1` | **exit 0，43 个场景通过**，日志 `.local/recheck-backend-final.log`。真实隔离 PostgreSQL/S3；涵盖既有业务与权限，以及通知、消息/原件缓存失效、维护、保留清除、模型对账、索引代次、证据采用和插件重跑。SMTP/模型传输为替身 |
| `make check` | **exit 0**；ruff、18 个模块边界合同及权威 OpenAPI/事件合同一致性通过 |
| `uv run alembic upgrade head`、`uv run alembic check` | 004/005 向前迁移成功，**无模型差异**；79 张表。旧无依赖缓存被置为失效而保留键，旧身份验证邮箱标记默认 false |
| `uv run python tools/export_contracts.py`、`npm run generate --prefix contracts/typescript`、`npm run check --prefix contracts/typescript` | **exit 0**；188 个 OpenAPI 操作，TypeScript 实际生成并通过 `tsc --noEmit` |
| `docker compose -f infra/compose.yaml --profile full config --quiet` | **exit 0**；包含维护调度器/worker。只验证配置，不代表容器整套部署验收 |
| `uv run python tools/smoke_oidc.py` | **exit 0**，日志 `.local/recheck-oidc.log`；本地 Keycloak 内部/客户两条 code+PKCE/JWKS/会话/CSRF/退出链路、设备注册/撤销通过，回查两个身份 email_verified 均 true。不代表生产 MFA |
| PDF 无网络容器 | `docker build -t fde-parser:local apps/api/fde/ingestion` 成功；通过 `run_pdf_renderer` 实际将两页合成 PDF 的第 2 页渲染为 PNG，返回 `container_no_network`。不是 subprocess 的隔离声明 |
| Mac 组合 | `cd apps/mac && zsh Scripts/test.sh` **exit 0，16/16**，日志 `/tmp/fde-mac-workflows-final.log`；同步、录制确认、执行元数据、停用、状态迁移以及既有安全合同 |
| Mac 恢复修复 | 相关筛选检查 **exit 0，4/4**，日志 `/tmp/fde-mac-recovery-review.log`；交换后崩溃再编辑保留三份、上传连续 12 次暂时失败后重开恢复、旧 failed 记录迁移及非幂等未知写不重发。未重复整个组合 |
| Mac 提交回执及最终 SDK | 分别运行 `Scripts/test.sh --filter syncWorkflowPagesQueuesReconcilesLostCommitAndBlocksExpiredOrphans` 与 `--filter testGeneratedContractPreservesNullableVersionAndIdentityFields`，均 **exit 0，1/1**；日志 `/tmp/fde-mac-sync-receipt-test.log`、`/tmp/fde-mac-final-contract.log`。包含最终合同重新生成/编译；保留上游 unused public import 警告 |
| Agent 可执行宿主 | `swift build --product fde-agent`、`python3 Scripts/smoke-agent.py` **exit 0**；实际子进程在合成回环服务上运行两轮、SIGTERM 后保存检查点。`zsh -n Scripts/package-agent.sh` 通过；未签名/安装 |
| Mac 与真实本地后端 | `python3 Scripts/smoke-transfer.py <私有 fixture.json>` 驱动实际 `fde-agent --once`，**exit 0**，日志 `/tmp/fde-mac-real-transfer.log`。独立合成 DB、两个逻辑设备、真实 API/worker/S3：设备 1 上传 → 设备 2 下行并修改上传 → 新进程设备 1 下行 → 两端重跑无新增版本。云端恰好 2 版本、两端 hash 相同、pending 均 0；不等于两台实际 Mac |

## 故障记录与复核

本轮首次资源/维护批次为 5 过、1 失败：纠错输出已按合同改为带位置的 spans，检查仍读取旧 text 字段。修正断言到同一原文的 spans 后，最终 43 个组合场景通过。PDF 首次手动渲染检查用错返回键 `image_base64`，按真实合同 `png_base64` 修正后通过；未改变渲染实现迎合检查。

Mac 首次新工作流替身将下载临时文件放在系统根目录，改为请求指定的受管目录后单独及组合通过。独立检查发现的交换后恢复与暂时失败次数上限问题已用故障场景重现并关闭。邮件外发的独立静态审查未发现实质缺陷；没有以此宣称真实 SMTP 或所有并发故障均已验证。

Starlette/httpx 弃用提示不影响通过，未为消除提示引入额外依赖。远端 CI 未运行。对象存储测试使用已存在的本机 MinIO 镜像及本项目独立卷；固定源码构建路径仍未实际构建验收。

## 沿用证据与未执行范围

上一轮候选执行过隔离备份恢复：全新 `fde_restore_verified` DB/bucket，核对 1 项目、1 固定交付、身份/成员数量、清单与原件 hash/大小，恢复代次递增、旧作业取消、recovery mode 开启。本轮没有重复整套恢复；不把上一轮记录说成当前 79 表候选已重新完成恢复演练。

没有执行生产部署、生产 IdP/MFA、获准模型效果、真实 SMTP、v42 团队与双机、Developer ID 签名/公证、TCC 与长录制、真实断电、官方来源租户或两周试点。东京服务器只读检查，无远端改动。具体外部条件见 [EXTERNAL_REQUIREMENTS.md](EXTERNAL_REQUIREMENTS.md)，Mac 详细证据见 [MAC_SUPPORT.md](../engineering/MAC_SUPPORT.md)。

规格 A01–A35 不与这里的自动场景一一等价；本地通过不代表 V1 全部验收或批准双向同步/连续采集上线。

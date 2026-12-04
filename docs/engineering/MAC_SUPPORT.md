# Mac 应用、后台核心与支持边界

## 当前状态（2026-11-30，0.6.0 已发布下载）

**0.6.0 / build 7** 已发布：[东京下载](https://fde.43.165.184.16.sslip.io/downloads/FDEWorkbench-0.6.0-mac.zip)。本地包为 `apps/mac/dist/FDEWorkbench-0.6.0-native-core/FDEWorkbench.app`，Apple 芯片、macOS 15+，未公证开发包。ZIP SHA256 为 `a2d1489aec67398afba230c054d5236dd06eab8fead4aa4670ad092e0ed2f3aa`；源码清单 `f0121c2cb4959d17d6b44a8612835139ce8b16d2756929431782805385df6058`（165 文件）。打包期间源摘要未变，65 个随包前端资源与 0.5.1 相同；新角色/历史界面尚需前端接线。没有关闭或替换用户原 0.5.1 进程。使用时先退出旧版本，再打开新包，在设置的「账号与设备」选择「登录账号…」。

本轮已补主应用前台录音/录屏、可播放的 M4A/MP4、私有 Keychain 与 ASWebAuthenticationSession 普通账号登录、匿名资料保留原件的显式认领、角色文件与系统指令、增量会话同步，以及 DSH ACP 接线。普通采集和普通登录不再以正式后台签名为通用前提；管理员再次认证和正式后台身份校验保持。源码完成仍需新包与真实使用验证，不能直接套用旧 UI 验收结果。

本轮证据按实际执行范围保留：

- 合成采集 **9 项通过**，不代表实际麦克风、屏幕或长时间音画验收。
- 统一原生 **34 项中先有 31 项通过、3 项 context fixture 失败**；修复 macOS `/var` alias 后，context 定向 **5 项全部通过（exit 0）**，覆盖 worktree、取消忽略规则、逃逸链接、digest 与 MEMORY 保留。不合并表述为最终候选一次整套通过。
- DSH 真实验证仅有 `initialize` 元数据握手，没有 `session/new`、真实模型 prompt 或付费模型执行证据。
- Claude/Codex 既有历史读取及 native 列表/读取/打开桥已实现；最后受影响的历史、增量同步、目录及桥检查 **24 项/5 套件全部通过，exit 0**。完整且不超过 4 MiB 的历史才导入，保存 provider ID，默认关闭云端同步，并隔离于旧客户端自动扫描的存储范围。新前端入口仍待接线。
- 最终包的真实 WebKit/PTY 合成 smoke **15 项通过，exit 0**。包内东京地址、媒体用途说明和回调 scheme 检查通过；东京 ZIP 摘要一致，HTTPS 下载返回 200、application/zip、8521771 字节。材料位于 `.local/mac-architecture-20261130/`，没有运行真实账号或音视频采集。

仍需开发多窗位置/会话恢复与草稿联动、原生语音、常驻侧栏预览 UI 和历史前端入口。重新登记为新 deviceID 后，原账号 + 旧 deviceID 的本机历史仍需聚合/迁移设计；云端副本未删除，后台用户数据保留。

实际使用需要用户完成自己的 CLI 本机登录并响应 TCC 请求。`agy`、`pi` CLI 尚未安装，已安装的 Antigravity GUI 不等于 `agy` CLI；五家真实执行与续接未完成验收。正式 Developer ID、公证、共享容器/XPC/登录项及后台持续运行实机检查另列为分发与后台条件，不要求用户为普通登录另申请账号。

## 历史版本与验证记录

以下保留各阶段原始记录；其中“当前”“本轮”“最终包”均指该段对应版本，不表示旧版本自动获得 0.6.0 的能力。

## 2026-11-30：0.5.1 模型与强度修复

当前开发包为 `apps/mac/dist/FDEWorkbench-0.5.1-model-settings/FDEWorkbench.app`（0.5.1 / build 6）。Claude/Codex 可选择模型与推理强度、手填模型 ID、重新读取配置；本机默认和当前会话覆盖分开，既有会话从输入区设置按钮调整。读取配置不改写用户文件，不执行模型 turn。Codex 实际读取 `gpt-6-astra / max` 和 6 个模型，真实客户端已显示目录；20 个定向 Swift 场景与前端选择/保存/继承联调通过。没有重跑录制、同步或管理登录旧套件。

DSH 已确认本机 rc.2 与原结构化通道不兼容，界面明确禁用该通道，终端入口和既有历史保留。Pi/Antigravity 未安装。签名、采集与设备连接的既有条件不因本次修复改变；此版本仍未签名。

## 2026-11-30：本地工作区与云端管理镜像

最终开发体验包为 `apps/mac/dist/FDEWorkbench-0.5.0-local-workbench-final/FDEWorkbench.app`，版本 **0.5.0 / build 5**，Apple 芯片、macOS 15+。日常页面从应用内 `fde-workbench://local/index.html` 加载；Web/API 地址均预设为东京 HTTPS 入口，上传主机明确限定为 `files.43.165.184.16.sslip.io`。云端管理使用独立 WebKit，会重新验证管理员身份，且没有本地执行消息桥。

本地资料、草稿、角色与会话无需云端登录；模型和强度留空时继承 CLI 配置。资料按账号/设备隔离，上传与会话副本使用持久队列。原生录制不再依赖云端登录；停止后提示归项目，明确选择后保留原件并同步当前账号的私人副本。项目普通成员权限不依赖管理员解锁。

最终原生包与 65 个随包前端文件已核对摘要，真实 WebKit 检查 **15/15 通过**；录制副本归属、响应丢失后的重试、设备隔离及相关 CLI/桥接检查通过。报告、截图及确切摘要位于包旁 `validation/`；阶段失败与最终结果见 `apps/mac/DEVELOPMENT_CHECKPOINT.md`。这些检查没有运行真实模型、采集硬件、写入 Keychain 或安装后台服务。

本机签名身份查询结果为零。此包可体验部分本地工作区和云端页面，但设备凭据连接与采集被开发配置主动禁用。前台采集和普通账号连接需要继续开发，不能笼统说成“等 Developer ID 即可”；现有正式签名后台的身份、共享容器、登录项和真实权限仍待相应验收。不要把下面旧包的 localhost 配置、旧摘要或旧验证结果套用到本轮候选。

## 2026-11-29 增量：轻量 Agent 会话

本轮开发包为 `apps/mac/dist/FDEWorkbench-0.4.0-capture-agent/FDEWorkbench.app`。该路径只是输出目录，包仍使用开发配置（localhost 默认地址）并受签名门控；不是可直接分发的正式版本。

已增加统一五工具结构化聊天（Claude、Codex、Antigravity、DSH、Pi）、角色提示词、按账号/设备保存的会话与消息、明确停止/归档/重开、最多八个独立工作台窗口。关闭窗口保留任务，退出应用会停止本机进程；重启标记中断，不自动重新执行。附件复制到所选工作区的受控路径；文件夹及小型 UTF-8 文本预览、隔离浏览器预览均在 Mac 执行。现有终端也保留有界输出历史。

CLI 使用独立进程组与三路管道，有限等待后终止；不是操作系统沙箱。身份撤销先持久封存已经接收的消息，再停止所有任务；迟到的旧账号回调不影响新连接。Web 桥同时核对顶层来源、真实网页登录身份与本机设备身份。协议、恢复、进程组和撤权只做了相关合成检查；最终开发打包通过，命令与初次失败见 [VALIDATION.md](../operations/VALIDATION.md)。

没有重复下方历史 WebKit/PTY 大套检查，也没有把它们归为本轮新候选的真实账号验收。当前未安装 `agy` / `pi`，其余启动器也未发出模型请求。签名、公证、正式设备登记、系统权限及五家实际登录仍需外部条件；本轮东京网页的实际采集联调不等于 Mac 原生录制验收。

以下为此前候选的历史证据与既有支持边界。

实施范围：`apps/mac` 是 macOS 15+ Swift Package，包含 SwiftUI 主应用 `FDEWorkbench`、可复用 WorkbenchCore、生成 API 客户端和独立后台 `fde-agent`。主应用含工作台 WKWebView 与本地打包的独立 xterm.js WebView。开发过程未写入用户 Keychain、请求 TCC 或通知授权、录屏、使用麦克风/摄像头、登录 Vibe42 或注册后台服务；只执行本地合成与开发回环检查。

## 主应用与使用方式（2026-11-29）

开发包启动后可直接在「终端」选择目录，运行真实 `/bin/zsh -l`。工作台默认 `http://localhost:5173`，后端默认 `http://127.0.0.1:8000`；页面未启动时显示连接失败与重试入口，本地终端仍可用。关闭终端会确认并结束本地 shell；Vibe42 终端关闭仅断开本机 attach，不上报远端任务已结束。主应用有菜单栏入口、同步/录制状态、设备与登录、系统通知设置；后台 Agent 与主进程独立。

- **工作台桥**：只接受 `window.webkit.messageHandlers.executionIntent.postMessage({run_id,action:'start'|'open'})` 两个字段；必须顶层、精确批准的 scheme/host/port、UUIDv7。深链接同为 `fdewb://execution/{UUIDv7}/{start|open}`。原生重新 GET run/binding，展示任务/提供方/计算机/工作区/仓库/Team/Profile，确认时再次核验。业务网页不能接触终端 handler、PTY、钥匙串或 Agent XPC。
- **隔离登录**：系统浏览器设备页下载严格 `{account_id,device_id,token,expires_at}` JSON；原生先验证账号和设备列表，再经明确确认保存共享钥匙串。未签名开发版禁用实际导入。用户点「登录工作台」时，原生创建 PKCE proof、设备 Bearer 申请一次性 code，在独立 WKContentWorld 对工作台同源 `/v1/auth/handoffs/exchange` POST 并保留 HttpOnly Cookie。Web `/v1` 必须同源反代后端；令牌/proof 不进入 URL、DOM、localStorage 或业务桥。每次退出清除独立 WebView 数据区。
- **独立终端**：xterm `6.0.0`、fit `0.11.0`、web-links `0.12.0` 精确锁在 `Terminal/package-lock.json`，资源与 MIT 许可随包。自定义 scheme 仅可读列明的本地资源，CSP 禁止网络；输入/二进制鼠标数据/resize 直接进 PTY，输出按 xterm 写回调背压。复制/粘贴需用户动作，多行或 ESC 粘贴预览确认；OSC 52（含查询）始终阻断；HTTP(S) 链接需原生确认，其他 scheme 拒绝。启用 xterm 辅助功能模式，保留原生 IME 组合事件处理；真实中文输入法组合键/长时间远程 attach 仍待设备矩阵验证。
- **同步**：可从后端读取项目分页或粘贴项目 ID，选择上传/双向模式和资料目录，显示基线、队列及持久冲突。可在 Finder 查看保全文件、恢复到未占用的新路径，以及重新授权原目录。跨进程先传临时隐式 scope bookmark，再由 Agent 建立自己的持久 bookmark；外置卷要求用户选择同卷、资料根外的保全目录。旧根 inode/path 不匹配时拒绝把新目录套用旧基线；不自动删除资料或保全内容。
- **录制**：来源来自 Agent，已授权才枚举屏幕/窗口、麦克风和摄像头；未授权只显示状态和原生授权按钮。开始/继续/暂停/封存经 typed XPC 与新鲜原生确认；页面重开从活动 manifest 恢复来源，电平、磁盘和最近样本/写入时间来自实际 Agent health。未签名/未启用/未连接时禁用并给出配置路径，不能假装录制成功。
- **后台与账号**：启用按钮先核验账号、写 App Group 内配置再调用 SMAppService；停止按钮先要求 Agent 封存再 unregister。只注册真实配置的 Team/Bundle/Mach service，共享 Keychain/App Group。重新导入设备后生成一次性 enrollment 标记，Agent 只消费一次，普通重启不解除账号停用门。退出/撤销停止账号关联传输、采集与执行；本地保留材料。
- **设备遥测**：Agent 每轮工作单独调度状态观察，最多每 60 秒尝试一次；先 GET 本设备 `/telemetry` revision，再带 If-Match/新幂等键 POST。只发运行标记、待处理数/最老入队时间、可用磁盘、`sync_conflict_count`、录制状态及轨道电平/样本与写入间隔/停滞标记、已封存未确认录制时长。冲突数是本机当前账号所有持久配对记录的总数，跨以前 device 命名空间，包含历史保全，不称“未解决数”；本机页面也显示配对的冲突/保全数和实际记录。未知值为 null，未录制时轨道为空；不发送路径、来源 ID、正文、终端字节或错误全文。最老时间来自队列 UUIDv7 的入队时间，不用退避期限；录制时长按每个会话跨轨道已封存区间的并集求和，未封存、坏尾、已确认片段不计。最后尝试时间持久保存以约束重启刷报；未知提交结果不重发，下次先 GET 对账。网络错误不会阻止同步或采集；账号撤销仍触发全局停用。
- **Vibe42**：加载人工审阅的 `V42DesktopTrust` JSON（`policy:{version,sha256,allowedCapabilities}`、`linkedV42UserID`、`verifiedTargetFeatures`），只核验固定 CLI，不安装或登录。设置含 resources、team show、team members、usage、usage --devices 五类人工只读报告，默认关闭；本机点击、whoami 身份/Team、版本/哈希及 capability effect 白名单都通过才执行。`--devices` 只是 usage 的固定选项，使用同一 usage read 能力。成功 JSON 原样保留在本机内存，既不上传也不记日志；不把未识别字段推断为统计值，usage 需要 owner/admin，失败提供登录/角色/矩阵检查提示。本次未执行真实 Vibe42 命令。结构化跨系统成员差异、账期/设备用量统计适配仍未实现：公开页提供命令和角色范围，capabilities 提供输入 schema，未获得输出字段合同与跨系统成员对应规则；已验版本矩阵的真实条目也尚缺实机证据。不能把资源可见等同业务权限一致。原生简报需 hash 预览确认后才发送，未知写入保持同一 key；本地 shell 只允许用户复制已审阅简报。

Apple 的[跨进程书签规则](https://developer.apple.com/documentation/security/accessing-files-from-the-macos-app-sandbox)与 [SMAppService](https://developer.apple.com/documentation/servicemanagement/smappservice)说明是上述书签和注册实现依据。此实现并不代替签名双进程验收。

```sh
cd /Users/code/qimiai/apps/mac
zsh Scripts/package-app.sh development /absolute/new-output
open /absolute/new-output/FDEWorkbench.app
# 仅重现 vendored npm 资源时需要；不会修改根 workspace。
zsh Scripts/vendor-terminal.sh
```

生产打包必须显式提供 Developer ID Application 身份、Team、两个 Bundle ID、Team 前缀 App Group、Mach service、HTTPS 工作台/后端与对象主机允许表：

```sh
zsh Scripts/package-app.sh production /absolute/new-output \
  'Developer ID Application: Example (TEAMID1234)' TEAMID1234 \
  ai.example.workbench ai.example.workbench.agent TEAMID1234.fdeworkbench \
  ai.example.workbench.agent.service https://work.example https://api.example \
  objects.example
```

脚本分别签 Agent 与主应用，验证身份，不接受空身份或 `-`。脚本不会安装、公证、注册服务、登录或写凭据。Agent、LaunchAgent plist 与本地终端资源均在标准 Contents 路径；生产包仍需真实证书/授权组、公证/Gatekeeper 与回滚分发验收。

开发回环可使用 `FDE_DESKTOP_CONFIG=/absolute/private.json`（遵循 `DesktopConfiguration`，`development:true`、`tokenEnvironment`/`tokenExpiresAt`/独立临时 `developmentStateDirectory`，参见 `apps/mac/Examples/desktop-loopback.json`）；token 仅取显式环境变量，后端必须 loopback。不得把凭据直接写配置或输出日志；正式包忽略此覆盖。此选项不是浏览器注册或正式 Keychain 验收。

## 已落地的核心

| 领域 | 实现 | 边界 |
| --- | --- | --- |
| 设备凭据 | Keychain 按账号隔离；AccountSession 对已撤销/过期设备关闭账号门、停止 Agent/执行观察、封存采集、释放书签并调用凭据删除；保留隔离的未确认材料 | Access Group 由签名配置提供；本次只用内存/环境替身，不读写真实凭据 |
| 目录 | security-scoped bookmark 创建/恢复/释放、stale 拒绝；重复/嵌套配对、云盘根、其他同步器根、真实 Git 根预检 | 第三方同步器根须宿主登记，不能可靠自动识别所有同步软件 |
| 本地状态 | SQLite WAL + synchronous=FULL + fullfsync；schema 1→2→3 事务迁移保留队列；账号停用门、Agent 自有恢复书签及原生重登记标记；新 schema 拒绝降级；租约、退避、背压、幂等内容核对 | 断电持久性不能由单元测试证明；需实际硬件故障验证 |
| 扫描/暂存 | FSEvents 提示、启动/周期补扫、丢事件全扫；普通文件允许表；逐组件 no-follow 打开、双读 SHA-256、读前后身份/mtime/ctime 校验、0600 暂存 | 不保证第三方数据库/虚拟机的一致快照；文件变动会拒绝暂存 |
| 下载/删除 | 校验下载哈希；原子交换把原实体放进保全目录；旧句柄继续写入原实体；删除/修改冲突保留双方；基线过期禁止上传和删除 | 保全目录不自动清理；必须与目标同卷；真实两机与编辑器持续保存矩阵未执行 |
| 网络 | URLSession HTTPS、设备 Bearer、拒绝重定向、所有业务写入幂等键、修改 If-Match；8 MiB multipart、断点 ETag、服务端验证后条件提交 | 对象存储主机必须明确允许；只允许显式 localhost HTTP 开发例外 |
| 录制 | ScreenCaptureKit 屏幕/窗口/系统音/麦克风；AVCaptureSession 单摄像头和独立麦克风；各轨道独立 AVAssetWriter；连续流与分段 writer 分离 | 捕获入口要求配置中的后台 Agent Bundle ID、已有授权和新鲜本机确认；已接原生来源选择、授权说明与有限 XPC；真实 TCC 仍待签名实机验证 |
| 录制日志 | UTC/主机单调时间锚点；独立轨道、序号、起止纳秒、编码、hash、大小、状态、缺口；每段自包含 MOV；尾段恢复标记；私有云确认 | 默认 60 秒封存只是实验配置；没有承诺无缝或固定秒数损失预算 |
| XPC | 有限方法协议；服务端与客户端都使用系统 code-signing requirement 限定 Team ID + Bundle ID；限制同一用户 | 已构建包含 Agent 的开发 app；未执行 Developer ID 签名或真实恶意签名进程接入回归 |
| 执行 | 固定 `~/.v42/bin/v42`、哈希/版本/能力级别白名单、参数数组模板、持久化不确定写状态；真实 PTY；稳定终端认领、状态观测；LocalPtyProvider | 验证矩阵无默认可信版本；没有运行本机 v42 或外部账号，未知版本关闭集成 |
| 意图 | `fdewb://execution/{UUIDv7}/{start\|open}`；顶层可信 origin；服务端重取 run/binding，核对成员/设备/项目/时效；本机确认后发起 | 已接 SwiftUI 原生核验/确认与简报预览，不能从网页传入“已确认”布尔值 |

## 已接通的非 UI 工作流

`AgentRuntime` 持有状态库独占锁，恢复本账号录制日志和书签，启动 FSEvents、周期补扫、同步及录制队列。签名模式提供受限 XPC 的状态、开始/暂停/停止录制和更新前封存方法；后台 Agent 不包含执行提供方、PTY 或网页桥。执行协调器由独立的原生执行宿主持有。退出信号取消工作并封存尾段、写入恢复检查点；正常退出不会注册或删除系统服务。

`SyncCoordinator` 持久保存账号/设备/项目/目录配对，注册服务端根，完整读取基线分页、写入冲突与保全结果后 acknowledge；消费增量后持久记录待确认游标，并用原幂等键确认。扫描产生 `sync.upload` 队列任务，实际调用 multipart 上传、验证与条件提交；收到确认后才更新文件基线和清理可重建暂存。HTTP 410、89 天未联系或失效基线会阻断旧任务；重建时不在云端快照内的本地文件进入待确认清单，不自动重新上传。恢复下载和删除使用预先落盘的操作标识；交换成功后、元数据保存前崩溃且目标再被编辑时，保留旧实体、当前内容与重新校验的远端副本，持久登记冲突后推进游标。

暂时性网络/对象上传失败对幂等任务持续重试，退避间隔封顶一小时，不能因累计 12 次失败永久丢失上传机会。打开状态库时恢复旧实现因 12 次失败停住的幂等任务，原幂等键保持不变；非幂等未知写仍进 reconcile。不可恢复的请求格式、权限、条件版本等错误进入待处理状态，不无限重放。已确认上传随后被另一设备推进版本时，原上传仍按回执完成，较新基线通过下行处理。

默认 `SyncPairing` 为上行模式；`bidirectional` 必须显式配置。远端改名会下载登记的新路径并保留旧实体作为待处理项；本地文件消失只产生待确认删除，扫描提示、排除规则和根不可达都不会自动删除云端。可信原生调用方可通过 `enqueueMutation` 明确提交删除、改名或历史版本恢复，通过 `restorePreserved` 把保全实体恢复到一个未占用的新路径。服务端当前只允许 active 资产历史版本恢复，已经清除的云端载荷返回 410。冲突及保全文件没有自动清理策略。

录制队列会先处理同轨较早分片，较早 writer 未完成时延后重试；本地已确认的分片重放直接完成。队列满不会把已封存媒体标为损坏，周期日志扫描补入遗漏任务。启动恢复复核 sealed 内容的哈希；尾段损坏、缺口及云确认继续使用 SQLite 为权威日志。元数据管线发送有实测起止时间的 gap 和最终 stop；旧日志中只有时间点、没有结束时间的缺口仍保留本地，不编造持续时长。Agent 的采集健康数据读取实际队列积压。

`ExecutionCoordinator` 把服务端核验、原生确认、Provider 启动/认领、元数据 outbox、If-Match 对账及关闭串联起来。启动前的未知结果标记、稳定句柄和最后本地观测时间均持久化；恢复不会自动再次启动或重发简报。brief 必须预览并核对 hash，发送前再次获取服务端允许内容；变化后重新确认。设备停用会取消观察并关闭本机连接。身份上报先读取当前设备的 `/execution-identities` 取得 revision，再使用实际 CLI 核验结果更新。终端字节仅返回原生调用方。

## 宿主与打包

构建 `swift build --product fde-agent`。运行入口为 `fde-agent --config /absolute/private-config.json --check-config|--once|--run|--status`。`--check-config` 不读凭据、不创建状态库；其他模式需要已有设备凭据。配置按 `AgentConfiguration` 的 Codable 字段提供：后端 origin、账号/设备、状态目录、允许的对象存储 host、轮询间隔、配对目录，以及生产 Team/Bundle/Mach service/App Group/Keychain group。

生产模式 `requireSignedIPC=true` 在启动时校验进程实际代码签名、Bundle ID 和 App Group 容器；缺少参数或不匹配即拒绝。无签名模式及环境凭据只允许显式回环 HTTP 开发配置，不能用于远程服务。环境变量名由 `developmentCredentialEnvironment` 指定，必须另给有效期；token 不写 SQLite、配置或日志。设备浏览器注册、跨应用共享 Keychain 和系统授权引导仍由正式客户端负责。

`Scripts/package-agent.sh` 提供签名打包脚本，强制显式 identity、Team、两个 Bundle ID、App Group、Mach service 和 sandbox 选择，拒绝 ad-hoc `-` 身份，并检查签名 requirement。它生成 Agent bundle、entitlements 和供拥有者应用嵌入的 LaunchAgent plist 模板；配置路径占位符必须在发布时替换。没有运行该脚本，没有签名/公证/安装/注册。`SMAppService.agent(plistName:)` 注册入口与原 loginItem 入口均需原生明确启用；脚本不会调用它们。sandbox 方案和完整主应用分发包仍须 M0 验证。

允许自动扫描的普通文件扩展名由 `ScanPolicy` 明确列出：文本/Markdown、PDF、Office 文件、CSV、RTF、常见位图和已封存音视频。此列表代表实现范围，不能替代 Office/PDF/图片样本的实际兼容验收。`.git`、整个发现的 Git 工作树、依赖目录、常见秘密文件/密钥、包、数据库及未列明格式、符号链接、未物化云文件会返回排除原因；按文件名过滤不是通用秘密内容检测器。用户取消选择或增加排除不会生成云端删除。

`RecordingUploadPipeline` 把本地 session/track/segment ID 与服务端 ID 显式映射；只上传 `sealed` 分片。对象 PUT 成功、上传完成和云端验证都不足以清理唯一副本，必须收到匹配 segment/hash/size/private version 的 `cloud-confirm`。不可恢复尾段标为 `corrupt`，保留本地文件供检查。

## 后端合同

通用约定见 `BACKEND_INTERFACES.md`，路由均为 `/v1`。客户端使用实际 assets/sync/capture/execution 路由：上传创建、签名分片、完成、验证查询、条件提交；受控版本下载；目录注册/基线/变更；私有采集会话/轨道/封存/云确认；执行记录/绑定读取和受限状态观察。设备注册必须来自已登录浏览器，Mac 核心不自行获取浏览器身份，也不处理 Vibe42 凭据。

服务端执行观察 DTO 只有状态、稳定终端 ID 和工作区变化标记；服务端设置接收时间，本机保留独立观测时间。v42 `blocked`/`done` 分别映射为 `waiting_for_person`/`round_complete`，断连保留最后一次实际观测时间。PTY 字节、命令输出、终端转录、简报正文、环境变量不会通过此 DTO 上传。Vibe42 与本地 PTY 的结束只表示执行/连接状态，不能自动完成任务或验收。

`WorkbenchAPI` target 通过 Apple Swift OpenAPI Generator **1.14.4** 在构建时生成公开 Types 和 Client，使用 OpenAPI Runtime **1.13.4**、URLSession transport **1.4.0**；传递依赖固定在 `Package.resolved`。`Sources/WorkbenchAPI/openapi.json` 是指向仓库 `contracts/openapi.json` 的符号链接，没有另维护合同副本。生成范围为 identity/assets/sync/capture/execution 标签。低层生成客户端不隐式携带凭据；高层 `BackendClient` 和上传管线执行本机账号/设备、来源、幂等与条件版本约束。

新版权威合同含递归 `JsonValue`（string/int64/number/bool/array/object/null）。固定生成器 1.14.4 对独立 `{type:null}` 分支给出不支持诊断，跳过该组件，却仍生成使用它的 DTO。`WorkbenchAPI/JSONValueCompatibility.swift` 只补此缺失的公开 Codable/Hashable/Sendable 类型，保留 Int64 与递归值；没有编辑权威合同、生成输出或把结构响应降级为任意 JSON。编译日志保留该诊断和上游未使用 `public import` 警告；升级生成器能正确生成该组件后应移除此 shim。

分片大小和分片长度来自服务端响应，并核对签名要求；当前服务端默认 8 MiB。空文件上传因服务端 `size > 0` 合同而显式拒绝。增量同步处理后可使用 cursor 确认接口保存服务端消费位置；HTTP 410 必须重新建立基线。上传客户端跨账号/设备变化会停止，不能把旧账号积压交给新凭据发送。

## Vibe42 公开合同核验

2026-11-28 浏览官方公开文档：

- [CLI overview](https://vibe42.ai/docs/cli/overview)：JSON 默认输出、错误信封、全局 `--agent-name`、继承官方 App 登录；没有 token/API-key 登录。
- [Command reference](https://vibe42.ai/docs/cli/commands)：`agent start/send --key`、稳定终端身份及 `agent.view.thread.v1` 前提；能力按名称和副作用级别过滤。
- [Terminals and agents](https://vibe42.ai/docs/cli/terminals)：`attach` 原始 PTY 字节与断开语义，`term watch` NDJSON；人工审批仍由人在终端处理。
- [Workspaces](https://vibe42.ai/docs/cli/workspaces)：工作区命令的实际参数。当前没有服务端登记绝对目录的 provisioning 合同，因此 `ws create` 入口明确拒绝，没有虚构 `--cwd`/`--path` 参数。

只凭文档不批准任何二进制版本。宿主启用前必须提供实际验证的 CLI 版本、SHA-256、能力名称及 effect；目标电脑的 thread 能力需独立核验。CLI catalog/JSON schema 未匹配即停止。主机签名、真实账号/团队与 attach 中文输入/剪贴板仍需 M0 测试。未知 `agent start/send` 结果持久化为待对账，不自动重复发消息。

每轮有界 `term watch` 与 `agent list` 对账分别处理失败；watch 超时或断流仍执行同轮只读对账，不据此推断执行完成。取消订阅会终止本机 watch 子进程并退出循环，取消后不再发起对账。

2026-11-29 追加核验官方 [Teams, sessions, notifications, and usage](https://vibe42.ai/docs/cli/account)：`team show`、`team members`、`usage` 与 `usage --devices` 均有公开只读语法；没有实现成员设置/移除、兑换码或邀请写操作。全局 `--team` 要求 Team UUID，绑定中的 `team` 应填写该 UUID；Profile 使用名称，computer/workspace 按官方约定可用 UUID 或名称。成员/用量原始报告本地可实现，缺真实账号只影响实样验收，不能将整个读取功能归为外部阻碍。

## 构建与验证

编译器：本机 Apple Swift 6.3.3，最低 macOS 15。Package 使用 Swift 5 语言兼容模式承接 Apple Objective-C capture/XPC callback；不是已完成严格 Swift 6 并发迁移的声明。没有第三方数据库、PTY 或采集依赖，使用系统 SQLite、Security、ScreenCaptureKit、AVFoundation 和原生 PTY。

在 `apps/mac` 执行 `zsh Scripts/test.sh`。脚本执行 `swift test --disable-xctest`；当只有 Command Line Tools 时，为其自带 Testing.framework 和 lib_TestingInterop 添加进程内搜索路径，不修改系统设置。普通 `swift test` 的初始失败来自此机没有 XCTest；初次实际 7 项测试还发现了 `/var` 与 `/private/var` 相对路径规范化差异，修复后必须重跑。

主应用阶段（2026-11-29）的定向检查：

- `zsh Scripts/test.sh --filter 'DesktopBoundaryTests|DesktopAPICompatibilityTests'`：**exit 0，3/3**，`/tmp/fde-mac-desktop-targeted.log`。验证 origin/顶层/闭合意图字段、终端输入/链接限制、一次性凭据文件和递归 JsonValue 在生成 DTO 中保留 null/bool/Int64。其后对 canonical origin 与凭据隔离调整，执行 `--filter 'DesktopBoundaryTests|agentTickAndRevocationStopAccountWithoutCredentialWrites'`，**exit 0，3/3**，`/tmp/fde-mac-desktop-last-core.log`。
- 执行与撤销关联检查 `--filter 'executionCoordinatorStartsOnceAndOnlyPostsMetadata|agentTickAndRevocationStopAccountWithoutCredentialWrites'`：**exit 0，2/2**，`/tmp/fde-mac-desktop-lifecycle.log`。schema 3/Agent 自有恢复书签变更后执行 `--filter 'migrationAndFileOperationRecoveryPreserveDurableState|agentTickAndRevocationStopAccountWithoutCredentialWrites'`：**exit 0，2/2**，`/tmp/fde-mac-desktop-migration.log`。
- 实际新旧 Agent 可执行文件检查 `python3 Scripts/smoke-agent.py dist/desktop-verified/FDEWorkbench.app/Contents/Library/LoginItems/FDEWorkbenchAgent.app/Contents/MacOS/fde-agent dist/dev-20261129/FDEWorkbench.app/Contents/Library/LoginItems/FDEWorkbenchAgent.app/Contents/MacOS/fde-agent`：**exit 0**，`/tmp/fde-mac-desktop-agent-migration.log`。旧程序创建 schema 2，新程序迁移至 3、完成两轮回环后台轮询与 SIGTERM 检查点，旧程序拒绝打开新状态。它不注册服务。
- 遥测定向检查 `zsh Scripts/test.sh --filter telemetryIsBoundedPrivateAndReconcilesLostAcknowledgement`：**exit 0，1/1**，`/tmp/fde-mac-telemetry-final.log`。证明丢失 POST 回执后读服务端新 revision、重启限频、队列不变、稳定入队年龄、跨轨道时长并集与账号隔离、未知值 null、闭合字段；仅用 transport 替身。初次测试编译缺少宏内部 `try` 已修正，第二次断言把 JSON 数值 2 误期待成浮点枚举，改为实际整数解码表示后通过。该次组合运行中的 Agent 撤权检查通过；没有为了遥测改动重跑未受影响的全套测试。
- 含最终 008 冲突计数合同，执行 `zsh Scripts/test.sh --filter 'providerReadReportsUseOnlyDocumentedReadTemplatesAndGates|telemetryIsBoundedPrivateAndReconcilesLostAcknowledgement'`：**exit 0，2/2**，`/tmp/fde-mac-final-read-reports-telemetry.log`。实际重新生成并编译当前 SDK（合同 SHA-256 `221312c26950f0b0d2ed57c8af439138dbf08dde94b5abe0cc3d4e674dae871a`）；验证五类只读参数、read effect/版本/哈希/白名单/新鲜点击门控、持久冲突跨旧设备计数且排除其他账号和辅助日志，以及生成 DTO 的 nullable 冲突数。没有调用真实 CLI。此前递归 JSON 与首轮遥测合同组合检查为 **exit 0，2/2**，`/tmp/fde-mac-final-ui-contract.log`。

本机实际打开开发 App 做了图形检查：导航、未连接工作台、目录选择、真实 zsh、中文 UTF-8 粘贴与回显、多行粘贴确认取消、权限未配置时禁用状态均可见。测试 shell 与 App 随后退出。没有把通过粘贴输入中文视为真实输入法组合键验收。独立终端 authored CSS 的 frontend-taste 检查为 **0 errors / 0 warnings**（vendor 文件不作为自编样式检查）；JS 与打包 shell 语法检查通过。

最终开发包（包含只读报告与冲突计数）：`/Users/code/qimiai/apps/mac/dist/FDEWorkbench-0.3.0-release-candidate/FDEWorkbench.app`。`release-candidate` 只是本地输出目录名；此包未签名分发、未公证、未安装或注册系统服务。

```sh
zsh apps/mac/Scripts/package-app.sh development /Users/code/qimiai/apps/mac/dist/FDEWorkbench-0.3.0-release-candidate
python3 apps/mac/Scripts/smoke-desktop.py apps/mac/dist/FDEWorkbench-0.3.0-release-candidate/FDEWorkbench.app
python3 apps/mac/Scripts/smoke-agent.py apps/mac/dist/FDEWorkbench-0.3.0-release-candidate/FDEWorkbench.app/Contents/Library/LoginItems/FDEWorkbenchAgent.app/Contents/MacOS/fde-agent
```

以上均 **exit 0**。构建 `/tmp/fde-mac-app-release-candidate.log` 中主应用 29.03 秒、Agent 1.20 秒；构建在最终功能改动之后。`/tmp/fde-mac-release-desktop-smoke.log` 的 **10 项均为 true**：业务桥顶层/严格字段、业务无终端桥、开发凭据必须独立临时状态目录、隐藏终端不以零尺寸结束 PTY、PKCE/独立 JS world/HttpOnly Cookie 登录交接、OSC52 不改剪贴板、实际 PTY resize、数据区 Cookie 隔离、终端无执行业务桥、UTF-8 与 ANSI 渲染。合成报告 `/var/folders/hy/cy6ptnwn3nj83wd8kp_r48r80000gp/T/fde-desktop-smoke-l6mvhntt/report.json`。`/tmp/fde-mac-release-agent-smoke.log` 证明实际最终 Agent 在遥测 HTTP 503 后继续两轮后台工作、60 秒内只尝试一次、SIGTERM 后持久化 shutdown 检查点。该检查使用标准库回环替身，不是正式后端遥测联调。

最终可执行文件 SHA-256：主应用 `741e85ff9459c14c9e6a6df93ec2178625004ec9c5214994bb5162883164da6b`；嵌入 Agent `7e71e8649e5f9833c065e68024dbd4a7d274d4e14061116bc00fd6a4e2b5e78b`。验证进程和临时 HTTP 服务均已退出；保留脱敏报告。未重复运行前述非 UI 的全量检查。

最终包的真实本地 API 遥测由 Owner 执行：使用上述嵌入 Agent `--run`、真实 localhost API 与隔离数据库 `fde_test_ui20261129`，临时配置/环境 token、`pairings=[]`，无目录配对或采集。GET telemetry 得到 `revision=1`，服务端观测为 current/online；`agent_running=true`、`pending_operations=0`、`sync_conflict_count=0`、`oldest_pending_at=null`、`disk_available_bytes>0`、`recording_state=stopped`、`recording_tracks=[]`、`pending_recording_duration_ms=0`。Agent 收到 SIGTERM 后 **exit 0**，测试设备随后已撤销。脱敏结果保存在 `.local/native-final/result.json`，对应截图保存在同目录。该结果验证最终 Agent→真实本地 API 的元数据上报，不代表签名 XPC、系统服务注册、真实账号登记或采集验收。

命令 `node .local/verify-native.mjs` 的 Agent 段成功，但后续 Admin 精确文本选择器未匹配 summary，故脚本整体 **exit 1**，不能将整个脚本列为通过。没有重跑 Agent；改为只读 `node .local/verify-read-models.mjs`，**exit 0**，确认 Admin 展示观测与设备撤销状态，并完成内外验收评论回读。此收口只补文档证据，没有改源码、重建应用或重跑 Mac 检查。

工作流接线组合检查（2026-11-28）：`cd apps/mac && zsh Scripts/test.sh` **exit 0，16 项全部通过**，日志 `/tmp/fde-mac-workflows-final.log`。覆盖原有 11 项安全/合同/PTY/watch 检查，以及五项工作流检查：基线分页→上传队列→提交响应丢失→单版本对账→删除保全→410 孤儿阻断；录制乱序封存与确认重放到云端 stop；执行只启动一次且只发元数据；Agent 撤权停用；schema 1→2 与下载/删除操作重放。媒体是合成字节，不是实际采集；PTY 仅运行本机 printf/sleep。

初轮新工作流检查为 3 过、1 失败：下载 transport 替身把临时响应放在系统临时根并尝试设置目录权限。已改为请求指定的受管下载目录，单独同步流程重跑通过，随后上述 16 项组合通过。原先 OpenAPI 的 Int64/nullable 问题已由 Owner 在权威合同生成处修复，字段测试仍保留；没有隐藏生成器诊断。

独立复查的两项恢复问题修复后，仅执行四项关联检查：`zsh Scripts/test.sh --filter 'swappedFileEditedBeforeCheckpointReopensWithThreeCopiesAndAdvancesCursor|twelveObjectFailuresRemainRetryableAndReopenToOneCloudConfirmation|migrationAndFileOperationRecoveryPreserveDurableState|testDurableQueueRejectsDifferentContentAndRecoversUnknownWrite'`，**exit 0，4/4**，日志 `/tmp/fde-mac-recovery-review.log`。分别证明交换后继续编辑的三份保全及游标推进、12 次对象失败后重开取得唯一版本/云确认、旧 exhausted 幂等记录恢复，以及未知非幂等写仍被阻断。该阶段测试方法总数为 18，没有为了数量重新运行未受影响的全套测试。

提交回执丢失且另一设备已推进版本的关联修复，执行 `zsh Scripts/test.sh --filter syncWorkflowPagesQueuesReconcilesLostCommitAndBlocksExpiredOrphans`，**exit 0，1/1**，日志 `/tmp/fde-mac-sync-receipt-test.log`。Owner 冻结最终后端合同后，执行 `zsh Scripts/test.sh --filter testGeneratedContractPreservesNullableVersionAndIdentityFields`，**exit 0，1/1**，日志 `/tmp/fde-mac-final-contract.log`，实际重新生成/编译 SDK；新生成日志仍有上游未使用 `public import` 的警告，没有编译错误。

`swift build --product fde-agent` **exit 0**，日志 `/tmp/fde-mac-agent-build.log`。`zsh -n Scripts/package-agent.sh` **exit 0**；只检查 shell 语法，没有执行签名。

`python3 Scripts/smoke-agent.py` **exit 0**，日志 `/tmp/fde-mac-agent-smoke.log`。该检查使用隔离临时目录、合成身份和标准库回环 HTTP 服务，运行实际 `fde-agent` 进程，检查两次后台轮询、SIGTERM 和持久 shutdown 检查点；没有连接真实账号或写入用户凭据。这证明非 UI 进程循环与退出恢复点，不代表 SMAppService、签名 XPC 或主应用退出后的正式分发验收。

真实本地后端联动：`python3 Scripts/smoke-transfer.py <Owner 提供的私有 fixture.json>` **exit 0**，脱敏结果 `/tmp/fde-mac-real-transfer.log`。使用独立 PostgreSQL、S3、API 和 general worker，实际 `fde-agent` 完成设备 1 上传 `资料.txt` → 设备 2 空目录下行 → 设备 2 修改上传 → 设备 1 新进程恢复后下行 → 两端再运行。两个逻辑设备分别执行 4/6 次 `--once`，最终队列均为零、云端恰好两个版本、两端 hash 一致；没有增加重复版本。首个脚本尝试因 fixture 已预置内容与脚本硬编码初始文本不一致，在启动 Agent 前停止；改为保留 Owner 提供的合成原文后完成联动。设备 token 仅通过子进程环境传入，未输出 token 或配置内容。

这次联动是同一物理 Mac 上两个合成设备身份和独立目录，**不是两台物理 Mac 验收**。设备身份由隔离 fixture 提供，未验证系统浏览器注册、真实 Keychain、签名 XPC、TCC 或 Vibe42。所有 Agent 子进程已退出；Owner 已确认专用 fixture 服务停止、对应端口不再监听。该非 UI 联动验证保持为历史证据，后续 UI 实施没有重复连接已停止的服务。

## 发布与实机门槛

本次未执行 Developer ID 签名、公证、稳定 Bundle ID/Keychain Access Group/App Group entitlement 的分发验证、SMAppService 真登录项启动、主应用退出后的独立 Agent 持续运行、TCC 拒绝/撤销/按月重新确认，也未执行两台实际 Mac 的 2 小时/8 小时录制、真实断电、睡眠/热插拔、磁盘满和音画漂移量测。

未批准双向同步、无缝录制、零尾段丢失、任意运行中文件支持或真实 v42 集成上线。非 UI Agent 和流程检查不能替代真实签名双进程、长期文件编辑竞态及音视频验收。管理目录不能指向配对资料根，下载保全目录必须同卷；生产状态库必须使用实际 App Group 容器。原生来源选择/确认、设备凭据导入和内嵌终端已实现；正式注册、签名权限与账号环境未做实机验收。

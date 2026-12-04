# 轻量 Agent 工作区

2026-11-30 的有效范围：Claude Code、Codex、Antigravity、DSH、Pi Agent。Mac 日常页面随应用打包，从 `fde-workbench://local/` 加载；本机持有采集、资料、工作区和 CLI 执行。云端保存获准同步的数据，客户端独立「管理中心」复用同一套云端页面。工作台负责会话目录、输入与附件、角色预设、消息定位和预览；CLI 自己负责工具执行、供应商登录和模型能力。

管理中心使用独立 WebKit 会话，没有本地 CLI 或工作区执行消息桥。进入前由服务端确认当前账号具有管理员身份，再经身份服务重新认证；解锁最长 15 分钟，并受原会话期限约束。设备凭据不能解锁管理区。普通账号的获准项目操作与文件预览不需要管理员密码。

## 日常使用

新会话先输入任务，再在输入区下方选择框架、职能、工作区和该工具支持的选项。角色改写与项目/名称/子目录默认收起，常用角色一选即用，需要调整时再展开。模型名称、推理强度均可留空，沿用 CLI 对当前目录解析的配置，不再自动传入 high。模型下拉可选本机目录、工具稳定别名或手动输入模型 ID；强度选择跟随该模型能力，未知模型可使用已核实的工具级档位。已存在会话可从输入区的模型/强度按钮调整，或切回继承；「重新读取配置」会重新观察 CLI，不改当前会话选择。显示的本机默认与会话覆盖分开，选择不会写回用户 CLI 配置。首次选择工作区使用 Mac 原生目录面板，也可在选定目录下创建一个子目录。访问权限默认完全访问（Pi 沿用自己的权限模型），原生窗口显示实际目录和权限；设置只作用于这个会话。

职能与底层 CLI 分开。新角色注册表包含通用、战略、架构、FDE、实现、审查六种内置职能，并支持有修订号的私人、项目与团队角色；旧页面仍使用其本地简版预设，新角色选择界面由前端接入。角色不新建后台 Agent、不自动调用其他 Agent、不改变文件权限，也不暗中安装 Skills。主提示词走 Claude 的追加系统指令或 Codex 的单次 developer 配置；长方法论和项目简报保存为工作区中隔离的参考文件，按需读取，不逐轮拼入用户消息。其它工具在首次、内容变化或中断恢复时附带简短指引。MEMORY.md 保留已确认内容，不自动把建议升级为事实。

全部工具的会话进入同一目录，按项目轻量分组。录音与资料不混入 Agent 历史。重命名、归档、继续和停止分开；收起页面或关闭一个工作台窗口不会结束其他会话。Mac 可开多个工作台窗口，共用进程宿主，各窗口独立查看会话。退出整个应用会停止本机执行；重开读取历史并标明中断，不自动重放任务。

文件拖入当前会话后复制到所选工作区的 `.fde-attachments/<conversation>/<attachment>/`，消息引用受控相对路径；当前上限每次 20 个、10 MB。目录预览限定在工作区，阻止 `..` 与逃逸的符号链接；首版预览 256 KB 以内的 UTF-8 文本。网页预览使用独立 WebKit 窗口，不共享业务登录，也不安装执行消息桥；支持普通网页和本机开发地址。

语音采用环境支持时的听写，结果先进入草稿，由用户发送。它与全局录音采集分开；不增加自动监听、自动朗读、语音任务编排。每条用户消息可从左侧节点条直接定位。

## 接入合同与维护边界

| 工具 | 正常聊天接口 | 历史继续 | 界面选项 |
| --- | --- | --- | --- |
| Claude Code | `--print --output-format stream-json` | `session_id` → `--resume` | 模型、effort、权限模式 |
| Codex | `exec --json` | `thread_id` → `exec resume` | 模型、推理强度、完全访问/只读 |
| Antigravity | `agy --input-format stream-json --output-format stream-json` | `conversation_id` → `--conversation` | 模型、effort、完全访问/plan |
| DSH | 本机原生 `--profile acp`，ACP v1 | 持久 provider session ID → `session/resume`；此版本不提供 load/history | 创建会话后透传实际模型与 reasoning_effort 选项，含工具定义的空值；不维护型号大表 |
| Pi Agent | `--mode json --print --session-id` | 按账号隔离的 session-dir 与固定会话 ID | 模型、thinking；不虚构权限开关 |

适配层只映射公开的会话、答复、工具活动和结束事件。未知事件忽略；退出码非零、缺少公开完成事件或协议错误均显示中断，不把进程消失当作成功。未开放的能力不显示开关。Pi 的完成事件使用 `agent_settled`，不以可能还会续跑的 `agent_end` 为完成。DSH 的 ID 不是 UUID。供应商账号、令牌和 CLI 的内部会话文件均不上传到东京。

本地进程在独立进程组内，停止和账号退出执行有限等待及终止兜底；不是 OS 沙箱，主动另建进程组的程序不受这个生命周期约束。CLI 环境仅继承必要的用户/路径/语言变量、配置目录和允许的模型设置变量，不继承工作台设备令牌；配置观察与启动共用这份白名单。历史按账号和设备分区；结构化消息与原始终端输出分开保存。原始终端保留最近 4 MB 输出，结构化会话达到 4 MB 后要求新建，保留原历史。

已连接账号的结构化会话通过设备专属队列同步私人副本，保留固定字节、连续序号与幂等键。新写入使用 `POST /v1/agent-sessions/{id}/turns`，只同步变化消息；旧快照中结果未知的请求先对账，再升级到增量。仅原设备可写，已有稳定消息不能悄然修改或丢失。云端列表和正文只供本人读取，提供分页；旧详情不传 limit 时保留完整读取以兼容旧网页。归项目后仍需保有项目权限，管理员不因此获得其他人的私人对话。云端只保存副本，不恢复 CLI；关闭视图与停止任务分开。匿名资料和会话不因登录自动转给当前账号。

既有 CLI 历史新增本机 `historyList/historyRead/historyOpen` 桥，需新前端提供入口。先明确选择工作区，Codex 走只读 App Server，Claude 采用隔离的内部 JSONL 兼容读取；不自动扫描全部目录。阅读不调用模型，打开完整且有界的历史后才加入本机会话目录，保留 provider session ID 供后续明确发送时续接。导入默认 `cloudSyncEnabled=false`，选择同步才建立私人云端副本；关闭同步只停止后续排队，不删除已有副本或撤回已发送请求。受支持范围和格式限制见 [NATIVE_SESSION_HISTORY.md](NATIVE_SESSION_HISTORY.md)。

首次接入以已安装版本的公开帮助和正式文档为准。当前存在 Claude、Codex、DSH 启动器；`agy` 和 `pi` CLI 未安装，这不表示 Antigravity 桌面应用不存在。没有进行真实模型调用；Claude/Codex 选择器已通过本机读取与界面验证，DSH ACP 已完成合成协议检查和真实 initialize 握手，未以真实会话调用验收。不能据此称五家真实执行均通过。老版本缺少参数或协议时明确报错，不静默切工具、重放任务或修改用户配置。

## 配置读取与选项来源（0.5.1）

| 工具 | 只读配置 | 可选值与限制 |
| --- | --- | --- |
| Claude | `${CLAUDE_CONFIG_DIR:-~/.claude}/settings.json`，工作区 `.claude/settings.json` 与 `.claude/settings.local.json`；投影模型/effort、模型映射和用户自定义菜单字段 | 稳定别名 Sonnet/Opus/Haiku/Opusplan 跟随 CLI 更新；自定义模型可手填。模型别名不是账号授权证明，CLI 仍负责解析模型与组织策略。明确选择 effort 时使用单次 settings overlay 覆盖高优先级 effort 环境值，不写配置文件 |
| Codex | 官方 App Server `config/read(cwd)`；失败时保守读取 `${CODEX_HOME:-~/.codex}/config.toml` 的模型/强度/profile 标量 | `model/list` 返回型号与每模型的强度；修复 macOS 管道短响应等待填满造成的假超时。磁盘 models_cache 绑定 provider/auth，不能在未验证身份时冒充当前账号目录，因此未直接复用 |
| Pi | `${PI_CODING_AGENT_DIR:-~/.pi/agent}/settings.json`、工作区 `.pi/settings.json` | 读取默认 provider/model/thinking 及模型强度设置，项目层是否采用由 Pi 信任状态决定；本机未安装，未验证真实目录或模型调用 |
| Antigravity | `~/.gemini/antigravity-cli/settings.json` 的模型显示值 | 本机未安装，尚未调用 `agy models` 将显示值与 slug/能力对应；不编造可调强度 |
| DSH | 由 `--profile acp` 读取本机原有配置，不另写 YAML 解析器 | `session/new/resume` 返回实际 configOptions，模型/强度用 `session/set_config_option` 透传；模型变化后重新采用其有效强度选项。完全访问只自动选 advertised allow_once，受限模式原生逐次询问；不是额外的系统沙箱。详见 [DSH_ACP.md](DSH_ACP.md) |

原生读取只投影明确字段，最多 1 MiB，支持指向普通文件的符号链接，实际打开后检查文件类型和大小；不把原配置、凭据或任意环境变量返回页面。模型级 efforts 缺失表示可用工具级候选，空数组表示已知没有可选强度，二者不得混同。

参考 [Zed 外部 Agent](https://zed.dev/docs/ai/external-agents) 与 [ACP 配置选项](https://agentclientprotocol.com/protocol/v1/session-config-options)：由 Agent 拥有鉴权、配置与能力，客户端渲染并透传会话选项。工作台不维护日期型号大表，不建立五套供应商设置中心。Claude 细节依据[模型配置](https://code.claude.com/docs/en/model-config)和[设置字段](https://code.claude.com/docs/en/settings-reference)。

## 开源参照及取舍

- [AionUi](https://github.com/iOfficeAI/AionUi)：参考统一多工具会话、工作区和助手预设；[助手配置说明](https://github.com/iOfficeAI/AionUi/wiki/Assistant-Configuration-Guide) 将职能规则与底层 Agent 分开。仓库为 Apache-2.0；不把整套桌面应用嵌套进现有工作台。
- [assistant-ui](https://github.com/assistant-ui/assistant-ui)：MIT 的 React 聊天组件库，可在需要复杂流式渲染时选择性使用；当前沿用已有 React、Markdown 与样式组件，避免为基础聊天增加第二套状态系统。
- [CloudCLI / Claude Code UI](https://github.com/siteboon/claudecodeui)：参考会话和文件体验；当前许可证为 AGPL-3.0-or-later 并附加署名等条款，不直接复制整套服务及权限系统。
- [Pi](https://github.com/earendil-works/pi)：MIT，参考其提示词模板与扩展边界，保持默认功能克制；[JSON 文档](https://github.com/earendil-works/pi/blob/main/packages/coding-agent/docs/json.md) 和 [CLI 文档](https://github.com/earendil-works/pi/blob/main/packages/coding-agent/docs/cli.md) 是适配依据。
- [Codex 非交互模式](https://developers.openai.com/codex/noninteractive)、[Codex App Server](https://developers.openai.com/codex/app-server/)、[Claude 程序化模式](https://code.claude.com/docs/en/headless)、[Antigravity 消息流](https://antigravity.google/docs/cli/headless/)、[DSH headless](https://github.com/deepseek-ai/deepseek-harness/blob/master/packages/bundle/headless/README.md) 是对应公开协议依据。App Server 只在读取元数据或用户选择的历史期间运行，不建立另一套常驻 Agent 服务；后续能力仍以实际使用和公开协议为依据。

验证与部署结果以 `VALIDATION.md` 的实际记录为准；本文不是五家账号或 macOS 系统权限已通过的证明。

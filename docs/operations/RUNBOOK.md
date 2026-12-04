# 工作台运行与交接

## 东京体验入口

2026-11-29 已部署独立体验环境：[内部工作台](https://fde.43.165.184.16.sslip.io/)、[客户门户](https://portal.43.165.184.16.sslip.io/)。本地私有 `.local/tokyo-preview-access.txt` 保存两类账号；客户用无痕窗口可避免与内部身份复用 SSO。演示项目已包含已发布进度和一份待验收的固定交付。

运行配置、启动顺序、私有文件权限和 guarded 回退步骤见 [体验部署说明](../../infra/preview/README.md)，实际证据见 [VALIDATION.md](VALIDATION.md)。这次部署保留原服务器服务与卷，未接入付费模型、邮件、Vibe42 或 Mac 实机采集；以下生产要求仍然有效。

## Web 与 Mac 入口

开发依次运行 `make dev`，另开终端运行 `make web`、`make portal`。浏览器统一使用 `http://localhost:5173`、`http://localhost:5174`；每个入口同源反代 `/v1` 到相应 API。IP 形式页面地址会重定向到 localhost，避免 OIDC 回调后的 host-only cookie 丢失。

`npm ci --ignore-scripts && make web-build` 生成独立 `dist/web` 与 `dist/portal`。生产分别放在两个 HTTPS 主机名；每个主机的 `/v1/` 代理到业务 API，保留 Host/Origin 与 Cookie/Set-Cookie，禁用缓存、关闭 SSE 响应缓冲，允许长连接，并保留下载 Range/If-Range 与 Content-Range。静态页面使用 `index.html`，哈希路径无需后端路由。`index.html` 不长缓存；带内容指纹的静态资源可以长期缓存。不要将 `/v1` 的错误回退为 HTML。

默认前端 API origin 等于页面 origin。生产应把 `FDE_INTERNAL_ORIGIN` 与 `FDE_API_ORIGIN` 设为内部 HTTPS 入口，把 `FDE_PORTAL_ORIGIN` 与 `FDE_PORTAL_API_ORIGIN` 设为门户 HTTPS 入口，并在 IdP 配置对应回调。Mac 包的 Web origin 使用内部入口，隔离登录交接依赖同源 `/v1/auth/handoffs/exchange`。禁止把 bearer/proof 加入页面地址。

Mac 构建、签名参数、当前开发包及系统权限边界见 [MAC_SUPPORT.md](../engineering/MAC_SUPPORT.md)。开发包可用本地终端；实际设备凭据导入、登录项、XPC 与采集必须由获准的签名宿主完成。

## 浏览器身份与未知结果

页面请求带 `X-FDE-Principal`，服务端在当前 cookie 身份下原子核对，再执行幂等缓存或业务操作；不一致返回 `409 identity_changed`，客户端清除旧权限世代。该头只是预期身份条件，不代替认证与权限。跨标签 CSRF 轮换最多恢复一次，仍使用原 HTTP 操作标识。

普通未发送文字仅在本标签的 `sessionStorage` 按身份/入口/会话保存，24 小时失效；不缓存已读消息、项目正文或令牌。消息开始发送前另保存固定载荷与业务 `client_message_id`，未知结果期间锁定编辑。权限变化、页面重开后沿同一消息核验；明确 `idempotency_policy_changed` 时仅更换传输键，让当前权限重新校验，业务消息标识不变。退出清除此身份的草稿和待核验操作。

## 运行单元

API、事件分发器、周期调度器和处理 worker 分进程。事件分发器用 PostgreSQL 事务咨询锁单写连续 position；生产者的 outbox 写入在同事务内串行确定提交次序。各 API 进程一个 LISTEN 连接仅用于唤醒，完整内容仍从持久事件表读取。断连、丢通知都不依赖内存恢复；私聊受众变更后旧游标须重新取当前基线与可见历史。

worker 使用 SKIP LOCKED、租约、心跳、有限退避与死信。完成时再次检查读取过的权限与租约；S3 写入、模型调用和 SMTP 发送前也取得权限、运行代次和作业锁，取消/代次切换与这些有界操作串行。取消、撤权或部署代次失效后不提交新有效结果。外部模型调用在发送前单独持久记录；未知结果保留对账状态，不自动重发。任务模板与原件是输入，模型只产候选；人工确认另建草稿需求和任务。

`python -m fde.processing.maintenance` 每分钟检查一次，以 UTC 小时窗口及数据库咨询锁幂等入队；`--once` 只入队一次。`python -m fde.processing.worker --queue maintenance` 执行分页生命周期、过期上传、同步 tombstone、事件和临时身份记录维护。`make dev` 和 Compose full 模板都已接入这两个进程。recovery mode 下不安排维护外部写入；恢复核验前不能启用清理和邮件。

推荐解析 worker 在专用宿主运行，能调用受限的 Docker daemon。解析容器只有只读单文件挂载，无网络、无 capabilities、非 root、只读根文件系统，并限制内存/CPU/进程/输出/时间。不要为了方便把生产宿主 Docker socket 挂给 API。Compose 的 `container-worker` 是可选进程模板，未配独立隔离执行环境时解析返回 unavailable；`make dev` 使用已验证的宿主 worker 路径。

## 配置与身份

生产需设置 `FDE_ENVIRONMENT=production`、不同 HTTPS 内部/门户 origin 与 API origin、获准 OIDC issuer/client secret、Secure cookie、内部 MFA、私有缓存加密密钥、对象存储凭据、数据地域与部署代次。启动校验拒绝示例凭据、关闭 MFA、明文 origin 和开发解析模式。

`FDE_OIDC_BACKCHANNEL_ISSUER` 仅用于容器内解析同一 OIDC issuer 的网络地址，JWT 的 issuer/audience 校验仍使用公开 issuer。生产后通道也要求 HTTPS。开发 Compose 的 Keycloak 配置和密码不得用于生产。

Mac 设备注册依赖已有浏览器会话；设备 token 只存 hash，应用端应保存到 Keychain。Mac WebView 使用带 PKCE 的一次性 60 秒会话交接。换账号不能复用旧设备或缓存；用户离开时撤销项目关系、设备及工作台会话，并另外按 Vibe42 Console 的实际权限执行离岗回收。工作台不能替第三方账号完成自动撤权。

## 对象存储与保留

正式对象键按项目和 SHA-256 隔离，私有缓冲另有 owner scope。multipart 只签发服务端生成的临时键；完成由 worker 流式校验大小与 hash，失败隔离。条件提交时复查权限和基线，发布引用固定版本。

本地 bootstrap 开启版本化，并只对 `uploads/` 临时前缀设置未完成 multipart 1 日终止、临时版本 2 日到期。正式资料不受这个 TTL 影响。生产生命周期应经合同与地域确认。周期调度已连接过期上传、资料清理和同步日志裁剪；部署后仍需观察维护队列和死信，不能只启动 API。

负责人可通过 `PUT /v1/assets/{id}/retention` 设置 `expires_at`、`retain_until` 和理由。到期立即禁止读取，保留约束只推迟物理清除；状态区分 pending/retained/shared_retained/purged。精确对象键下的历史版本和删除标记一并清理；仍有合法共用引用或已校验上传时保留对象，后续维护再判断。

删除同时使检索、处理结果、预览及缓存密文失效，清理按引用与项目范围执行；已发布清单保持历史事实，已依法删除的载荷返回不可用。缓存键仍保留，不让重试重新执行旧写入。对象版本化不等于独立备份；现有本地备份不自动销毁，生产备份保留规则必须另行确定，恢复副本仍需核对当前删除/到期事实。

## 通知与邮件

站内通知持久保存当前可见的固定文案与对象标识，不保存私聊/资料正文。已读与负责人待办的处理状态分开；事件日志到期不会抹掉尚待处理通知。客户通知走独立门户投影，离群或撤权后不继续返回原对象提示。

邮件默认 `FDE_EMAIL_DIGEST_ENABLED=false`。启用须配置 `.env.example` 中的 SMTP 参数，使用验证证书的 SSL（默认 465）或 STARTTLS。各用户通过内部/门户 `notifications/email-preference` 显式订阅；首次设置需 `If-Match: 0`。只使用 IdP 当前已验证邮箱，不接受请求传入任意收件地址。迁移 005 前的身份默认未验证，需要重新完成真实 OIDC 登录。

每位订阅者每天 UTC 最多一次摘要，只含当前授权未读和待办计数；不含项目名、消息正文或附件。发送前复查权限、订阅、邮箱、代次与租约。`notifications.email_deliveries` 独立记录发送意图；`unknown` 表示可能已投递，应按 message_id 向邮件服务核查，不能通过删除账本或重跑旧作业再次发送。本次仅模拟 SMTP，未向任何地址发送邮件。

## 模型与检索

项目 AI 策略默认无外发许可。负责人可分别允许 provider/地域、客户资料、代码与特定 Agent。示例 `FDE_MODEL_PROVIDERS_JSON` 为空；启用时每个条目须含 `base_url`（HTTPS、兼容 API 前缀）、`region`、`api_key_env`、`models`、`purposes`，密钥只从指定环境变量读取，不入审计。

已实现兼容 chat/JSON、图片 OCR、音频 multipart ASR 和 embedding 的适配合同，未以付费模型实际验收。PDF OCR 页在无网络解析容器内按选择范围渲染，原件正文经项目策略放行后才调用模型。每日调用额度在并发调用前串行核算；发送前锁定并重新读取 AI 策略。`ModelInvocation` 只存元数据与使用量。负责人使用项目 `model-invocations` 接口查看待对账调用，核对提供方记录后以 `POST /v1/model-invocations/{id}/reconcile` 记录结论；旧 call_key 始终保留，不变成可自动重发的调用。

中文检索使用 jieba + PostgreSQL simple 全文及 pg_trgm；语义检索使用 pgvector 精确余弦距离。先建立按可读原件、受众、当前索引代次过滤的关系，再排序截断。语义查询与语料嵌入都经同一模型网关，必须匹配 provider/model/维度/index version。没有实际向量就不会编造语义结果。索引代次保存固定配置和来源清单，回退只切换已构建版本；更换 embedding 配置须给新代次明确生成向量，不能混入旧模型结果。

OCR/ASR 和人工纠错产生独立、带原页/时间位置的处理结果；`POST /v1/ingestion/results/{id}/adopt` 明确选择证据，后续检索和插件读取所采用版本。插件 `rerun` 创建新运行，`comparison` 核对相同原件输入并显示差异，不修改旧确认结果，不重复建任务。

任务简报经 `/v1/executions/{id}/brief` 获取；没有客户资料外发许可时，不包含任务标题、描述或资料。返回要求可信原生界面预览，之后才发送。浏览器意图只含不透明标识，不接受终端命令或字节。

## 备份与隔离恢复

`tools/backup.py` 仅操作本地 Compose；生产应使用获准的托管数据库快照/PITR 和独立对象备份。工具用一致数据库快照、pg_dump、对象多版本和删除标记，生成 SHA-256 清单。恢复只接受不存在的 `fde_restore_*` 数据库及同名隔离 bucket，拒绝覆盖已有环境。

```sh
uv run python tools/backup.py create .local/backup-<唯一批次>
uv run python tools/backup.py restore .local/backup-<唯一批次> --target fde_restore_<唯一批次>
```

恢复完成后校验身份/成员数量、固定清单 hash，以及每个有效原件引用的实际大小和 SHA-256。恢复实例自动递增代次、开启 recovery mode、取消旧未完成作业，将旧执行标成 unknown。原件不会因为“恢复成功”而自动外发或重新执行。

恢复实例不接入用户流量；先核对现行客户授权、删除/保留规则、设备和 IdP 状态、交付引用、对象权限，再决定允许的作业和新代次。当前工具未自动接管任何生产切换，也不承诺未实测的 RTO/RPO。

## 可观察性与故障

`/health/live`、`/health/ready` 用于进程与 DB 连通性；管理员 `/v1/admin/status` 返回队列、事件延迟、执行等待、同步游标、录制登记、模型账本、逻辑存储与设备状态。`/metrics` 为管理员认证的 Prometheus 接口。HTTP tracing 使用无正文的 OpenTelemetry hooks，实际 collector/exporter 接入需按部署环境配置。

Agent 每 60 秒最多尝试一次设备遥测，服务端接收时间 120 秒内才算当前报告。失败不阻塞同步/采集；结果未知的下次报告先 GET revision，再 POST 新观察。旧客户端未报冲突数时为 null，不能按零汇总；冲突数包含本地当前账号历史保全，不能解释为未解决数。记录不含文件路径、正文或终端字节。Vibe42 CLI 用量报告目前在原生本机查看，管理端未获得账期输出合同前显示未上报。

日志不打印私聊、资料、终端字节、模型正文和访问令牌。业务错误是 problem+json；数据库冲突返回可识别的事务错误，由客户端保留同一幂等键处理。不要对未知外部副作用盲重试。

可从 `Job.error_code`、状态与 lease、Correlation ID 开始定位；如需正文诊断，应走单独受控授权，不把业务正文加入通用日志。死信先判断权限、损坏输入、提供方结果未知或配置缺失，再决定新处理版本。

## 发布边界

本次没有提交、推送或创建 PR。已在获准东京体验环境发布冻结镜像与静态文件，未发布到公共镜像仓库；不视为生产验收。CI 工作流已编写，远端 CI 尚未运行。数据库迁移只能向前，破坏性 downgrade 主动拒绝；新兼容变化须新增迁移，不重写已经使用的初始 SQL。

当前迁移至 `010_agent_sessions`。006 为门户验收快照的精确回填，007 增加设备遥测，008 增加 nullable 冲突计数，009 增加管理员再次认证状态，010 增加私人 Agent 会话副本。升级顺序为备份→前向迁移→API/worker→Web/Mac。只运行受影响的合同、类型及业务检查，不因发布重跑无关历史套件。

当前东京候选为 `20261130-6d1963942065`，位于 `/opt/fde-workbench/releases/20261130-6d1963942065`，由 `current` 指向。应用镜像 ID 为 `sha256:f7426cf5e44e4327a865cea4b1576ba42b0b4c74adf4e9bdf483b9e45b9951c7`。管理员在 Web 或客户端独立管理中心重新认证，最多 15 分钟后锁定；普通项目授权独立生效。客户端管理浏览器不持有本地执行桥，也不是离线管理数据副本。

迁移时先确认现有数据库健康，再执行 `docker compose --env-file /opt/fde-workbench/shared/compose.env --profile operations run --no-deps --rm migrate`，避免新发布目录的相对挂载路径触发依赖容器重建。所有变更使用 `/var/lock/fde-preview-deploy.lock`。本轮备份为 `/opt/fde-workbench/backups/database-before-20261130-6d1963942065.dump`，配套保存 compose 和 Nginx 配置；已确认归档可列出，未做恢复演练。

本轮 guarded 回退只恢复旧应用镜像、配置和 `current`，保留兼容的前向迁移及数据卷，禁止 downgrade/`down -v`。旧候选 `20261129-a75690839c7c` 仍保留。初次启动探针失败后已核对实际状态，再以 `.local/deploy-local-first-20261130/resume-activation.sh` 只恢复应用切换，未重跑迁移。此脚本绑定候选、旧指针、备份、数据库版本与镜像 ID，不能作为未来版本通用重试脚本；后续回退需重新评估兼容性。

`make check-ui` 要求依赖已启动及应用端口空闲，只创建自己的 `fde_test_ui_*` 数据库和进程组；退出只停止自己启动的进程，保留 fixture DB 便于诊断。CI 先安装 Chromium、启动开发 Keycloak，再执行此入口。当前本地各组成场景已分别运行，编排脚本与远端 CI 不据此自动标记为执行通过。

生产启动前仍需真实 IdP/MFA、存储地域与备份策略、获准模型样例、Vibe42 版本/账号/权限、Apple 签名宿主与双机长时间验收。P12 官方来源必须取得指定租户授权，P11 两周试点必须实际执行。当前不能扩大为正式客户使用或宣称规格全部验收完毕。

设计依据：[FastAPI 安全依赖](https://fastapi.tiangolo.com/advanced/security/oauth2-scopes/)、[PostgreSQL 锁](https://www.postgresql.org/docs/18/explicit-locking.html)、[SQLAlchemy 行锁](https://docs.sqlalchemy.org/en/20/core/selectable.html)、[Keycloak OIDC](https://www.keycloak.org/securing-apps/oidc-layers)、[MinIO 官方源码版本](https://github.com/minio/minio/releases/tag/RELEASE.2025-10-15T17-29-55Z)。这些资料支持实现选择，不替代已执行的软件验收。

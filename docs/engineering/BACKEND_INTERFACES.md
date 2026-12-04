# 开发共用接口（实施约定）

## 2026-11-30 工作台重构接线

保留既有上传、收件箱、权限和发布协议。新增接口以 `contracts/openapi.json` 及生成 TypeScript 类型为准；下表是前端接线说明，不代表界面已经完成。普通资料归项目仍为私人内容，共享团队与发布客户是另外的明确动作。

| 功能 | 接口与关键约束 |
| --- | --- |
| 统一资料 | `GET/POST /v1/materials`，聚合私有收件箱、录制与获准文件；标识为 `inbox:<uuid>` 或 `asset:<uuid>`。支持项目、类型、标题检索、未归属和游标分页；先上传文件版本再登记资料 |
| 整理资料 | `PATCH /v1/materials/{id}`、`POST /{id}/assign` 用 `If-Match`；`POST /v1/materials/assign` 接收最多 100 个 `{material_id,revision}`，全批原子成功或冲突。仅可整理收件箱来源，普通文件先导入 |
| 团队共享 | `POST /v1/materials/{id}/share` 提供所选 `asset_version_id`、`project_id`、`visibility:"team"`，生成独立团队副本，私人原件保留；给客户仍走既有发布流程 |
| 原文定位 | `GET /v1/materials/{id}/evidence` 返回所选处理结果的 spans；后续页携带首屏 `result_id`，被替换时返回冲突，不把不同解析版本拼起来 |
| 角色 | `GET/POST /v1/personas`、`GET/PATCH /{id}`。列表是摘要，打开角色后才读长方法论；有内置、私人、项目与团队范围，编辑用修订号；团队写操作要求管理区解锁 |
| 项目共识 | `GET/PUT /v1/projects/{id}/brief`；首次 `If-Match: 0`。提议用 `/brief/proposals`，接受/拒绝用 `/{proposal_id}/decision`；生效编辑和确认要求浏览器登录身份与 CSRF，设备可提议，不能自称人工确认 |
| 会话同步 | `POST /v1/agent-sessions/{id}/turns`，原设备连续序号、稳定消息 ID、每批最多 100 条；未知结果重放同一请求。只读历史用 `GET /turns?after=<sequence>&limit=50`；默认旧详情仍返回全量以兼容旧网页，新页面必须使用分页 |
| 产物与交接 | `POST/GET /v1/artifacts`、`GET/PATCH /{id}`、`GET /{id}/source`。卡片固定来源会话与消息，项目归属不公开私人会话。文件与 HTTPS 预览链接只引用，服务端不主动访问预览 URL |
| 原生登录 | 系统认证会话访问 `/v1/auth/native/start`，固定回调只给短效 code/state；原生 `/native/exchange` 用 PKCE 换设备凭据，凭据不进入网页。普通登录不依赖后台签名，也不解锁管理员区域 |

Mac 的会话桥继续用已有 `create/configure/send/read`。新增 `personaID`、`coreCharter`、`workflowRules`、`playbookMarkdown`；旧 `roleName/instructions` 仍有效。`personas/persona` 操作读云端角色，`refreshContext` 明确刷新当前角色版本与已确认的项目摘要。角色保存为本机会话快照，创建角色不会改写任何 CLI 全局配置；推荐强度不覆盖用户/CLI 的实际选择。

既有 CLI 历史桥：先 `chooseWorkspace`，再 `historyList {workspaceToken,tool,cursor?,limit?}`，tool 目前为 claude/codex。返回项目含 native 生成的 `sourceToken`；`historyRead {sourceToken}` 返回只读消息、`complete` 和限制说明，不上传或恢复会话。`historyOpen {sourceToken,projectID?,fullAccess?,cloudSyncEnabled?}` 只在正文完整且编码后不超过 4 MiB 时原子加入本机目录，原 provider ID 保留；不启动模型。导入记录在旧客户端不读取的本机范围内保存，默认云端同步关闭；只有显式 true 才进入私人增量队列，`configure` 可改这些导入会话的开关。不要把原始路径、CLI session ID 或可执行文件当页面自定参数，不自动归项目或自动导入所有历史。详见 [NATIVE_SESSION_HISTORY.md](NATIVE_SESSION_HISTORY.md)。

首次发送在当前工作区 `.fde/sessions/<账号范围摘要>/<会话ID>/` 生成 `ROLE.md`、`PLAYBOOK.md`、`PROJECT_CONTEXT.md`、`MEMORY.md`。长方法论不逐轮放入用户消息；Claude 使用追加系统指令（支持动态系统提示的版本），Codex 使用单次 developer 配置，其他通道仅在首次或角色变化时附带简短上下文。MEMORY 文件保留人工确认内容，不自动把模型建议记成事实；不承诺“永不遗忘”或免费上下文。

前台录音/录屏属于主应用宿主，切页或关窗口不结束；停止后生成可播放 M4A/MP4 并保留原始分片。实际权限需用户响应系统提示。后台登录项仍要求其正式签名与 XPC 校验。

新增会话事件 `agent_session.turns_synced` 只包含序号和变化消息 ID，通过既有私人 SSE 发给 owner；页面据此刷新消息，不轮询/反复上传整段对话。CLI 协议完成事件仅代表一轮结束，不能替代任务、交付或客户验收。

Python 3.12；FastAPI、SQLAlchemy 2 同步 Session；PostgreSQL，所有领域各占一个 schema。包根 `apps/api/fde`。模块目录各含 `models.py`、`service.py`、`routes.py`，路由对象名 `router`。跨模块只调用 service，不能引用其他模块 ORM；基础设施可载入所有模型用于迁移。

## 基础

`fde.core.db` 导出 `Base`（DeclarativeBase）、`Entity`（id: str UUIDv7、revision: int、created_at/updated_at: UTC datetime）、`new_id()`、`utcnow()`、`SessionLocal`。

模型继承 `Entity, Base`，设置 `__tablename__` 和 `__table_args__ = {"schema": "模块名"}`。字符串 ID 为 String(36)，JSON 用 JSONB，时间 DateTime(timezone=True)。不跨模块设置 ORM relationship。

`fde.core.api` 导出：

- `Schema`（Pydantic BaseModel，extra=forbid）；`Router`（APIRouter，使用统一事务/认证/幂等路由）；`Context`；`get_context(request)`（Depends）。
- `permission(action, resource)` 返回 openapi_extra 字典；写法 `@router.post("/v1/projects", openapi_extra=permission("project.create", "project"))`。每个路由必须声明；公开路由由 Owner 单独定义。
- `ctx.db` 同一请求 Session；`ctx.actor`（id/kind/is_admin/device_id）；`ctx.require(action, project_id=None, *, audience="internal", owner_id=None, participants=None)`；`ctx.version(row)` 强制 If-Match；`ctx.get(Model, id, lock=False)` 只查对象，不代替授权。
- `ctx.emit(type, project_id, object_id, revision, *, payload=None, audience="internal", owner_id=None, participants=None)` 与 `ctx.audit(action, project_id, object_id, details=None)` 写同事务。
- `serialize(row, fields=None)` 返回可 JSON 编码字段字典。对外响应须主动选字段，禁止直接返回敏感身份/令牌。
- `Problem(status, code, detail, **extra)` 从 `fde.core.errors` 导入。

API 不自行 commit/rollback。所有变更（POST/PATCH/PUT/DELETE）统一要求 Idempotency-Key（首次结果保留至少 24 小时，内容不同 409）；更新由各服务在锁行后执行 ctx.version。只允许 JSON 响应和受控下载，GET SSE 使用独立读会话。分页 limit 1..100 和 after（UUID）返回 items/next_cursor，不返回总数。

受保护请求可携带 `X-FDE-Principal` 声明页面绑定的当前身份；服务端在认证后、业务处理与幂等缓存之前比较实际 actor.id，不一致返回 `409 identity_changed`。浏览器读写和 CSRF 恢复请求均携带此头，仅重新获取 `/v1/auth/me` 时省略；旧设备客户端可省略，不改变其现有认证合同。

幂等缓存记录资产版本及消息修订依赖；重放须复查当前权限、门户投影和来源状态。资产/消息删除使相关缓存密文失效但保留键，返回 `410 idempotency_source_invalidated`；消息编辑后的旧响应不得重放。不可通过删除幂等记录来重新执行旧业务写入。

## 授权

`fde.access.service.authorize(db, actor, action, project_id=None, *, audience="internal", owner_id=None, participants=None)`。

动作：`project.create` 管理员；`project.read` 内部成员；`project.edit` owner/editor；`project.manage`、`project.publish` owner；`portal.read` 客户已授权项目；`portal.submit` customer_submitter/customer_confirmer；`portal.confirm` 仅 customer_confirmer；`execution.start` owner/editor；`private.read`/`private.edit` 仅 owner/participants；`admin.manage` 管理员。管理员不越过 private 参与者限制，不替代客户确认。

`filter_projects(db, actor, action="project.read") -> list[str]`。`set_membership(db, actor, project_id, principal_id, role, active=True) -> dict`，首建项目 Owner 可直接 `create_project_access(db, actor, project_id)`；撤权递增权限修订。`revision(db, project_id) -> int`。`identity.service.get_actor(db, principal_id) -> Actor`、`principal_summary(db,id) -> dict`。

## 跨模块服务

- projects: `get_project(db, project_id) -> dict`（存在性）；`portal_project(db, actor, project_id) -> dict`（只读发布投影）。
- requirements: `get_task(db, actor, task_id) -> dict`；`create_candidate_requirement(ctx, project_id, title, description, evidence, source_run_id) -> dict`（只建草稿，不确认/发布）。
- assets: `get_version(db, actor, version_id) -> dict`（id, asset_id, project_id, sha256, size, storage_key, filename, audience, owner_id）；`validate_release_versions(db, actor, project_id, version_ids) -> list[dict]`；`read_version_bytes(db, actor, version_id) -> bytes`；`invalidate_asset(db, actor, asset_id)`。门户下载另查明确发布版本的投影，不能以普通客户上传权读取项目内资料。
- delivery: `portal_version_allowed(db, actor, version_id) -> bool`，只查发布投影。
- delivery: `get_release_detail(db,actor,release_id)` / `portal_release_detail(db,actor,release_id)` 用于内外 GET 交付详情，新增 `acceptance: {id,revision,release_id,manifest_sha256,principal_id,decision,comment,created_at}|null`。列表与写响应保持原形状；门户从 `PortalRelease.acceptance_snapshot` 读取，不 join 内部验收。迁移 006 仅回填相同 release/project/manifest 且决定状态一致的已存在记录。`requirement_publication(db,actor,project_id,version_id)` 只返回该固定需求版本的发布时间或 null，内部 `RequirementDetailOutput.published_at` 由此取得（团队确认响应复用此详情 DTO）；不得以“已团队确认”推断已发布。
- processing: `enqueue(db, *, kind, project_id, actor_id, payload, idempotency_key, queue="general", max_attempts=5) -> dict`；持久队列由 Owner 实现。资料 worker 入口 `fde.ingestion.service.handle_job(db, job_dict) -> dict`；处理结果完成前重验权限，不直接写业务正文。
- model_gateway: `invoke(db, actor, project_id, purpose, provider, model, input_data, *, contains_customer_data=True) -> dict`。默认拒绝外发；所有真实 ASR/OCR/LLM/embedding 只经此入口；本地确定性替身明确标记，不伪称真实模型。
- notifications: `emit(db, actor, type, project_id, object_id, object_version, ...)`；Owner 封装在 Context。

## 工作流边界

作业提交结果及外部副作用使用 `processing.service.fence_result` / `storage_effect`，按项目权限修订 → 运行代次 → 作业租约 → 领域对象的顺序取得必要锁。外部写入持有取消/代次屏障；不能在先锁领域结果后再反向获取作业锁。读取元数据的 `workflow_status` 不做对象授权，调用模块必须先验证所属资源。

`ingestion` 的纠错输出为带位置的 `spans`；新结果保留原结果，以独立 adopt 接口选择有效证据，不改原件版本或已有业务确认。`search` 已构建的索引代次具有固定配置和来源清单，激活旧代次只切换指针，不重新构建并覆盖其内容。`plugins` 重跑创建新 Run，比较同项目、同原件版本输入；只有显式确认才创建业务对象。

`notifications` 持久通知与事件保留期分离，固定脱敏文本，读标记与负责人待办处理状态分离。摘要只发给自愿订阅者当前已验证邮箱；发送账本在 SMTP 前独立持久化，未知结果不随父事务回滚消失、不自动重发。该独立事务仅用于副作用账本，不改变普通业务请求的事务约定。

## 设备观测与管理汇总

`GET /v1/devices/{device_id}/telemetry` 仅允许路径对应的有效设备 Bearer，返回 `{device_id,revision,received_at}`；未上报时 revision 为 0、时间为 null。`POST` 同路径提交最新快照，始终要求 Idempotency-Key 与 If-Match（首次为 0），成功返回 `{id,device_id,revision,received_at}`。服务端设置 received_at，每设备只存一份当前快照。浏览器和其他设备不得上报或重放；公共路由在幂等缓存之前执行 `x-device-id-param` 校验。客户端每 60 秒先 GET 当前修订号，再 POST 新观察；结果未知时下轮先对账，不盲目重复旧观察。

请求只接受 `agent_running:bool`、`pending_operations:int[0,1e9]`、`sync_conflict_count:int64非负|null`、`oldest_pending_at:带时区时间|null`、`disk_available_bytes:int64非负|null`、`recording_state:prepared|recording|paused|stopped|interrupted`、`pending_recording_duration_ms:int64非负|null`，以及最多 8 条 `recording_tracks`。轨道仅含 `kind:screen|system_audio|microphone|camera`、`rms:有限数[0,1]|null`、`seconds_since_sample/seconds_since_write:有限非负数|null`、`stalled:bool`。未测量值必须 null。sync_conflict_count 是此设备当前账号的持久冲突记录数，包含历史保全，不表示未解决数量；兼容旧 Agent 省略该字段，省略和显式 null 均将本次观测存为未知，管理响应始终包含该 nullable 字段。待录制上传时长是同会话已封存、未云确认、可上传片段跨轨道时间区间的并集；不计坏尾、未封存片段。快照不接受路径、正文、原始错误或客户端声称的 online；观测不生成业务活动事件。迁移 007 创建此表，依赖 006；迁移 008 只追加 nullable 冲突计数列，旧行保持 null。

`GET /v1/admin/status` 仅管理员。保留原顶层字段，新增明确 DTO 分组 `job_queue/events/executions/devices/provider_reports/sync/capture/model_usage/storage/client_telemetry`。管理组合层允许只读聚合各领域持久元数据，不向领域模块开放其他 ORM。设备、提供方报告、同步目录明细各最多 100 条并返回 has_more；计数覆盖全部记录。所有字段均不含项目标题、正文、账号令牌、私有路径、提供方账户或 CLI 输出。

设备 received_at 距统计时刻不超过 120 秒时为 current，之后为 stale，无记录为 unreported；仅 current 且设备未撤销、未过期、身份有效时计为在线，Agent 是否运行单列。过期数值仍作为上次报告展示。提供方报告为设备自述，24 小时时效按现有执行校验；不等于服务器核验 CLI 版本矩阵。同步游标为服务端确认记录；仅 discovered 的操作表示尚无结果回传，不能解释为真实本地积压。sync.conflict_count 只合计仍有效设备的 current 非 null 报告，没有当前已测量值时为 null；真实上报 0 才返回 0。conflict_status 为 current/stale/unreported，分别表示至少有一份当前值、仅有过期值、未取得数值；conflict_reported_device_count/conflict_stale_device_count/conflict_unreported_device_count 标明有效设备内的覆盖范围，conflict_oldest_report_at 是计入总数的最早报告时间，120 秒后失效。该合计保留设备本地记录口径，不进行跨设备去重，不代表未解决冲突。采集聚合是服务器已登记片段/轨道/缺口，跨轨道时长相加不代表客户端待上传并集。

模型用量按当前 UTC 日汇总调用账本；prompt/completion/total 分别返回供应方实际报告的 tokens 与覆盖调用次数，没有报告为 null，不把缺失记成 0。原件存储统计版本逻辑字节与未清理对象键去重登记量；24 小时新增量是新增逻辑版本量，包含版本恢复，不是净物理增长。实际对象存储占用、磁盘压力判定、来源延迟、Vibe42 Credits 用量、CLI 版本矩阵核验结论尚无上报，保持 null/unreported，不伪造实时数据。

## 验证

Owner 提供 `tests/conftest.py`：真实 PostgreSQL 隔离测试库，`client` FastAPI TestClient，`actors` 为 admin/editor/viewer/customer/other_customer 的 Actor，`headers(name)` 返回 Bearer 和新 Idempotency-Key。`client` 使用当前依赖 DB，测试负责通过 API 建立自己的项目；不要依赖其他测试顺序。不使用 SQLite 冒充 PostgreSQL 语义。

只添加能覆盖重要行为的集成场景；自行先编译/静态检查，最终组合验证由 Owner 执行。

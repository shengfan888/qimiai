# FDE Workbench

依据 `docs/product/source/` 里的 **Development_Spec_Final** 实现的内部工作台、独立客户门户、Mac 主应用及后端。前端直接使用真实 API；Mac 将业务 WebView 与本地 xterm/PTY 终端隔离。当前可以本地运行业务流程，尚未部署生产或通过真实账号、签名设备和客户试点验收。

**从这里开始读：** 文档索引、分工和进度见 [docs/README.md](docs/README.md)；界面规范见 [DESIGN.md](DESIGN.md)；后端（GPT）先读 [AGENTS.md](AGENTS.md)，前端（Claude）先读 [CLAUDE.md](CLAUDE.md)。

当前范围见 [实施状态](docs/history/IMPLEMENTATION.md)，实际命令及限制见 [验证记录](docs/operations/VALIDATION.md)。

## 已有功能

| 入口 | 功能 |
| --- | --- |
| 内部工作台 | 项目与成员、客户组织与邀请、客户提交与澄清、需求版本及团队/客户确认、任务与提交关联、材料请求、范围变更、固定交付及验收回读 |
| 资料与处理 | 私有收件箱、批量/分片上传与刷新后续传、固定文件版本、PDF/图片/文本/音视频预览、Office 提取位置、OCR/ASR/纠错结果审核采用、全文与语义检索、索引代次、插件候选及重跑比较 |
| 协作与运行 | 内部/客户讨论、固定证据与媒体位置引用、未读、通知与待办、作业取消、设备管理、默认关闭的邮件订阅、模型策略与未知调用对账、运行状态和设备遥测 |
| 客户门户 | 已发布的进度/需求/交付、自己的提交及材料回执、获准讨论、确认与验收、受限导出；不加载内部工作台模块 |
| Mac | SwiftUI 主窗口与菜单栏、独立本地终端、受限执行意图与原生确认、设备登录交接、目录配对/冲突保全、录制来源与权限界面、后台 Agent 和遥测 |

模型、邮件、第三方执行和采集不会因打开页面而自动启用。Vibe42 只在提供已核验的版本/哈希/能力与身份配置后启用，没有默认可信版本。真实采集、后台登录项和凭据共享需要签名宿主与用户系统授权，见 [Mac 支持边界](docs/engineering/MAC_SUPPORT.md)。

## 本地启动

需要 Python 3.12、uv 0.12.9、Node 22.14+、Docker；Mac 需要 macOS 15+ 与 Swift 工具链。依赖使用仓库锁文件。

```sh
uv sync --frozen
npm ci --ignore-scripts
cp .env.example .env
make dev
```

保留上面的终端，再分别运行：

```sh
make web
make portal
```

`make dev` 启动本项目 PostgreSQL、S3、开发 Keycloak，向前迁移，构建无网络解析容器，再运行双 API、事件分发、调度和三个 worker。Ctrl-C 停止本次宿主进程，Docker 数据卷保留。停止依赖可运行 `docker compose -f infra/compose.yaml --profile identity down`；不要添加 `--volumes`。

| 入口 | 地址 |
| --- | --- |
| 内部工作台 | [localhost:5173](http://localhost:5173) |
| 客户门户 | [localhost:5174](http://localhost:5174) |
| 内部 API / 开发接口文档 | `http://localhost:8000/docs` |
| 门户 API | `http://localhost:8001/v1/portal` |
| 开发身份服务 | `http://localhost:8080/realms/fde` |
| PostgreSQL / S3 | `127.0.0.1:55432` / `127.0.0.1:59000` |

浏览器使用 **localhost**。两个 Vite 入口分别将同源 `/v1` 转发到相应 API，避免登录回调与 cookie 主机不一致。`127.0.0.1` 页面入口会转到 localhost。不要将开发服务直接暴露为生产服务。

开发 realm 的 `internal` / `fde-local-internal-only`、`customer` / `fde-local-customer-only` 仅供本地合成样例。首次登录后，用实际 OIDC issuer 和 subject 初始化管理员，不按邮箱合并身份：

```sh
uv run python tools/bootstrap.py admin --issuer http://localhost:8080/realms/fde --subject '<实际sub>'
```

管理员可在「组织与运行」建立客户组织，再创建项目、生成邀请代码；客户在独立门户接受。邀请不会自动发送邮件。

MinIO 默认从固定官方源码提交构建，已有可信镜像可设置 `FDE_MINIO_IMAGE`。本次本地验证使用本机已有镜像和本项目独立数据卷；默认源码构建路径不等同于生产存储选型验收。

## Mac 与构建产物

```sh
zsh apps/mac/Scripts/package-app.sh development /绝对路径/新的输出目录
make web-build
```

Mac 脚本生成 `.app`，不安装、不注册登录项、不请求系统权限。当前开发包位置和限制见 [MAC_SUPPORT.md](docs/engineering/MAC_SUPPORT.md)。Web 构建分别输出 `dist/web`、`dist/portal`；正式部署需要两个独立 HTTPS 入口，并将各自同源 `/v1` 反代 API。配置边界见 [运行手册](docs/operations/RUNBOOK.md)。

## 工程边界与验证

- `apps/api/fde`：18 个领域/支持模块，跨域通过 service；PostgreSQL 向前迁移到 `008_device_sync_conflicts`。
- `apps/web`、`apps/portal`：两个独立 React/TypeScript/Vite 入口。
- `packages/workbench`、`packages/viewers`、`packages/ui`：认证与数据层、上传预览、共用样式。
- `apps/mac`：SwiftUI 宿主、后台 Agent、同步/录制/执行核心、生成 API 客户端及独立终端资源。
- `contracts`：权威 OpenAPI、事件合同与生成 TypeScript；`infra`：迁移、Compose、隔离解析器与开发 OIDC；`tools`：开发、恢复、合同和浏览器验收工具。

```sh
make check
uv run alembic check
uv run pytest
npm run check:boundaries
npm run build
uv run python tools/export_contracts.py --check --check-typescript
zsh apps/mac/Scripts/test.sh
```

`make check-ui` 在已有数据库/S3/开发 Keycloak 上创建新的 `fde_test_ui_*` 数据库，启动自己管理的 API/Web 进程，执行真实登录、业务闭环、文件恢复和会话隔离检查。要求 8000、8001、5173、5174 空闲；不会杀掉已有服务或重置共享数据库。默认用本机 Chrome，CI 使用 `FDE_E2E_BROWSER_CHANNEL=chromium`。会话 fixture 只存 `.local` 且权限 0600，不应提交或分享。

测试按改动影响运行，实际通过项目及未执行项以验证记录为准，不要求每次重复全部命令。当前没有提交、推送或部署。真实模型效果、Vibe42 输出合同与账号、Apple 签名/双机长录制、生产身份与客户试点列在 [外部条件清单](docs/operations/EXTERNAL_REQUIREMENTS.md)。

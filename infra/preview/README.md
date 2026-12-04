# 东京体验环境

这是单机、独立数据的体验部署，使用现有宿主 Nginx 终止 HTTPS。内部工作台、客户门户、文件上传分别使用独立域名；API、对象存储和身份服务只绑定宿主回环端口。数据库和解析 broker 不发布端口。

## 部署输入

- 本机构建的 linux/amd64 应用、解析器、broker 镜像，以及固定版本的数据库、身份和对象存储镜像。服务器上的 Compose 没有 `build`。
- `compose.env` 指定镜像与原点，`application.env` 保存应用配置。实际文件位于服务器 `/opt/fde-workbench/shared`，该目录权限 0700，普通配置 0600。
- `realm.json` 使用独立随机账号和客户端密钥。导入文件由 UID 1000 读取，0400；解析客户端密钥文件由 UID 10001 读取，0400。凭据不进入仓库或前端构建。
- `db-init.sql` 只在本项目新数据库卷第一次初始化时创建身份数据库。不要拿它代替业务迁移。
- 客户端和 broker 协议、目录映射、资源上限及清理限制见 [parser/README.md](parser/README.md)。只有 broker 挂载 Docker socket；业务进程没有 Docker 管理权限。

发布目录为 `/opt/fde-workbench/releases/<candidate>`，当前目录由 `/opt/fde-workbench/current` 指向。Nginx 模板渲染后安装为 `/etc/nginx/conf.d/fde-preview.conf`；证书为 `/etc/letsencrypt/live/fde-preview/`，沿用宿主已有 Certbot 续签任务。

## 有序启用

使用 `/var/lock/fde-preview-deploy.lock` 排除本项目并发部署。先校验导出归档的 SHA256 和已加载镜像 ID；执行 `docker compose --env-file /opt/fde-workbench/shared/compose.env config --quiet`，不要输出含密钥的完整配置。

1. 启动 `db storage identity`，检查数据库健康和身份发现端点。
2. 使用同一应用镜像执行 `docker compose --env-file /opt/fde-workbench/shared/compose.env --profile operations run --no-deps --rm migrate`，仅新环境再运行仓库 `tools/bootstrap.py storage` 初始化体验桶。增量迁移前先备份并确认数据库健康；`--no-deps` 防止新发布目录的相对挂载路径导致数据库容器被意外重建。
3. 启动 `api parser dispatcher scheduler worker media-worker maintenance-worker`，确认 API `/health/ready` 及服务状态。
4. 切换 `current` 后先执行 `nginx -t`，成功才 reload。验证外部 HTTPS、真实 OIDC 登录、一次上传与客户交付预览。
5. 首位内部账号真实登录后，使用仓库 `tools/bootstrap.py admin --issuer <exact-issuer> --subject <exact-subject>` 授予管理权限。不要按邮箱自动合并或授权身份。

这是体验配置：`FDE_ENVIRONMENT=development`，但开发身份绕过关闭、会话 Cookie 为 Secure/HttpOnly、访问需要真实 OIDC。生产 MFA、正式域名、模型、邮件、Vibe42 和 Mac 实机条件仍按外部验收清单处理，不把此环境视为生产验收。

## 运维与回退

在当前 `preview` 目录用同一 `compose.env` 查看 `ps` 和必要服务日志。日志已限额；不要打印环境变量、完整认证请求或业务材料。若 broker 报 `cleanup_uncertain`，先核对以 `fde-broker-` 命名的实际容器和本项目 spool，再重启 broker；不要把不明状态当作已清理。

首次部署为有序启用新身份和队列的 C 类变更。回退采用 guarded：撤回新增 Nginx 入口、通过 `nginx -t` 后 reload、停止本 Compose 项目，保留数据库和对象卷。不要执行数据库 downgrade、`down -v` 或删除对象。部署前 Nginx 配置备份位于 `/opt/fde-workbench/backups/nginx-before-fde.tar.gz`；它不是业务数据恢复演练。

2026-11-30 后端当前候选为 `20261130-backend-ace8758a88eb`，数据库 013；Web、portal 及已有 Mac 下载保持此前版本。C 类增量的回滚边界是首次写入/晋升增量会话：在此之前可核对后恢复旧镜像并保留前向 schema；发生后不得让 010 旧 API 接收写请求，否则会话的两种表示可能分叉，须前向修复或另做明确数据协调。禁止 downgrade 或删卷；不要套用首次部署的撤回整个环境流程。管理员管理区仍需重新输入密码，普通项目权限独立于解锁状态。

当前精确候选、镜像、备份和运行核对证据在 `.local/deploy-architecture-20261130-final/`；前版回执在 `.local/deploy-local-first-20261130/`，首次部署历史在 `.local/deploy-tokyo/`。最终状态见 [实施检查点](../../docs/history/IMPLEMENTATION.md)，具体恢复边界见 [RUNBOOK](../../docs/operations/RUNBOOK.md)。

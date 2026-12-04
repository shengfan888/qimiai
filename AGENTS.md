# AGENTS.md（给 GPT / Codex：后端负责人）

本仓库由两个模型分工开发：**GPT 写后端，Claude 写前端**。你是后端负责人。动手前按顺序读：

1. `docs/README.md`：文档索引、当前进度、"待对方处理"表
2. `docs/engineering/ARCHITECTURE.md`：系统图、文件归属、分层规则、扩展点
3. `docs/engineering/CONTRACTS.md`：前后端唯一的约定（HTTP、原生桥、状态词表、错误码）
4. `docs/engineering/BACKEND_PLAN.md`：你的工作包 B0–B7，每包的改动、合同和验收
5. 需要了解产品时读 `docs/product/PRODUCT.md`、`docs/product/FEATURE_MAP.md`

## 你负责的文件

- `apps/api/**`、`workers/**`、`infra/**`、`alembic` 迁移、`tools/*.py`（`tools/frontend/` 除外）、`tests/*.py`
- `contracts/**`（生成）以及 B0 新建的 `contracts/bridge/v1/`
- `apps/mac/Sources/WorkbenchCore/**`、`WorkbenchAgent`、`WorkbenchAPI`、`CWorkbench`、`CSQLite`、`apps/mac/Tests/**`、`apps/mac/Package.swift`
- `apps/mac/Sources/WorkbenchDesktop/Bridge/**`（B0 从 `DesktopChatAdapter.swift`、`DesktopWorkbenchAdapter.swift` 拆出）、`NativeLoginSession.swift`、`NativeAgentClient.swift`
- `.github/workflows/backend.yml` 里的 `backend`、`mac-core` 两个任务

## 不要改的文件

`apps/web`、`apps/portal`、`apps/desktop`、`packages/**`、`tools/frontend/**`、`tests/browser/**`、`package.json`、`DESIGN.md`、`docs/design/**`、`docs/product/**`，以及 `WorkbenchDesktop` 里除上面列出之外的文件（界面壳归 Claude）。需要前端配合时，在 `docs/README.md` 的"待对方处理"表里加一行，写清是什么、为什么、对应合同的位置。

`tools/repo-template/AGENTS.md` 是给会话工作区用的模板，不是本文件，别动。

## 硬规则

1. **合同先行**：先改 `CONTRACTS.md` 和 `contracts/` 里的结构，再写实现；合同只加不改，弃用的旧字段至少保留一个版本；每次改动在 `CONTRACTS.md` 末尾"变更记录"写一行。
2. **状态只说真话**：没有真正完成就不返回成功；结果不确定就返回 `unknown`。用户能看到结果的路径上不许 `try?` 吞错、不许空 `catch`。
3. **错误要有错误码**：桥上返回 `errorCode`（见合同第 4 节），HTTP 返回 problem+json 的 `code`；给人看的文字用中文。
4. **幂等和修订号**：写操作接受 `operationID` / `Idempotency-Key`；可并发修改的对象用修订号，冲突返回当前值。
5. **迁移先读后写**：先上能读新旧两种格式的代码，再迁移数据，最后删旧格式。
6. **不删用户的东西**：原件不可变；工作树、草稿、待同步内容不自动删除；归项目不扩大可见范围。
7. **业务域独立**：域之间只调用对方的 `service`，不引用对方的 `models`；新域在 `.importlinter` 里加规则。
8. **测试只补改动的地方**，不重跑无关的大套测试；涉及身份、持久化、执行生命周期的改动要有针对性用例。
9. **不提交密钥**，不改演示环境的口令以外的线上配置，除非计划里写了。

## 每个工作包怎么交

- 分支：`gpt/backend-b<N>-<短名>`，例如 `gpt/backend-b1-intake`。一个包可以拆成几个小 PR。
- 提交信息前缀：`backend(B<N>): …`
- 交付前全部通过：

```bash
uv run pytest tests -q
uv run ruff check apps/api tests tools
uv run lint-imports
uv run python tools/export_contracts.py --check --check-typescript
(cd apps/mac && swift build && swift test)
npm run build   # 确认没有把前端弄坏；前端报错时停下来，在"待对方处理"里登记
```

- 交付时更新 `docs/README.md` 状态表里你那一行（做到哪、没做什么、怎么验证的），并在 `BACKEND_PLAN.md` 对应包下面勾掉完成项。
- 汇报要分开写：已验证的（附命令和结果）、没验证的、需要真实账号或设备的。

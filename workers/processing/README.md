# 处理进程

入口是 `uv run python -m fde.processing.worker --queue general` 和 `--queue media`。
领域队列、租约、取消与副作用语义集中于 `apps/api/fde/processing`，解析/模型/索引分派位于 `apps/api/fde/ingestion`。分发器独立运行 `uv run python -m fde.notifications.dispatcher`。

解析生产模式需要专用宿主上的 Docker 执行环境；无网络解析容器的创建参数在 `fde.ingestion.sandbox`。不要给普通 API 容器挂载宿主 Docker socket。具体配置、死信处置与恢复代次见 `docs/operations/RUNBOOK.md`。

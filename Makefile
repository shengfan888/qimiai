.PHONY: setup services migrate api worker dispatcher maintenance check contracts test dev web portal web-build check-ui
setup:
	uv sync --frozen
services:
	docker compose -f infra/compose.yaml up -d db storage
	uv run python tools/wait_services.py
migrate:
	uv run alembic upgrade head
api:
	uv run uvicorn fde.main:app --host 127.0.0.1 --port 8000 --no-access-log
worker:
	uv run python -m fde.processing.worker
dispatcher:
	uv run python -m fde.notifications.dispatcher
maintenance:
	uv run python -m fde.processing.maintenance
check:
	uv run ruff check apps/api tests tools
	uv run lint-imports
	uv run python tools/export_contracts.py --check
contracts:
	uv run python tools/export_contracts.py
test:
	uv run pytest
dev: setup services migrate
	docker build -t fde-parser:local apps/api/fde/ingestion
	docker compose -f infra/compose.yaml --profile identity up -d identity
	uv run python tools/wait_services.py --identity
	uv run python tools/bootstrap.py storage
	uv run python tools/dev.py
web:
	npm run dev:web
portal:
	npm run dev:portal
web-build:
	npm run check:boundaries
	npm run build
check-ui:
	uv run python tools/frontend/check-ui.py

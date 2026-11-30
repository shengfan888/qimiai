FROM python:3.12.11-slim@sha256:47ae396f09c1303b8653019811a8498470603d7ffefc29cb07c88f1f8cb3d19f
RUN pip install --no-cache-dir uv==0.12.9
WORKDIR /app
COPY pyproject.toml uv.lock ./
COPY apps/api ./apps/api
RUN uv sync --frozen --no-dev
COPY alembic.ini ./
COPY infra/migrations ./infra/migrations
ENV PATH="/app/.venv/bin:$PATH"
RUN useradd --uid 10001 --create-home fde
USER 10001
CMD ["uvicorn", "fde.main:app", "--host", "0.0.0.0", "--no-access-log"]

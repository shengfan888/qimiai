"""Run the browser gates using a fresh, isolated local database and owned processes.

Requires the bundled Postgres, MinIO and development Keycloak already running.
Does not terminate existing listeners, reset shared databases, or use production accounts.
"""
import json
import os
import signal
import socket
import subprocess
import sys
import time
from pathlib import Path
from urllib.request import urlopen

import psycopg
from psycopg import sql

ROOT = Path(__file__).resolve().parents[2]


def main():
    for port in (8000, 8001, 5173, 5174):
        with socket.socket() as probe:
            if probe.connect_ex(("127.0.0.1", port)) == 0:
                raise SystemExit(f"Port {port} already has a listener; stop your own dev stack first")
    name = f"fde_test_ui_{int(time.time())}_{os.getpid()}"
    with psycopg.connect("postgresql://fde:fde-local@127.0.0.1:55432/postgres", autocommit=True) as db:
        db.execute(sql.SQL("CREATE DATABASE {}").format(sql.Identifier(name)))
    env = {**os.environ, "FDE_ENVIRONMENT": "development", "FDE_E2E_LOCAL": "1",
           "FDE_DATABASE_URL": f"postgresql+psycopg://fde:fde-local@127.0.0.1:55432/{name}",
           "FDE_INTERNAL_ORIGIN": "http://localhost:5173", "FDE_PORTAL_ORIGIN": "http://localhost:5174",
           "FDE_API_ORIGIN": "http://localhost:8000", "FDE_PORTAL_API_ORIGIN": "http://localhost:8001",
           "VITE_API_ORIGIN": "http://localhost:5173", "VITE_PORTAL_API_ORIGIN": "http://localhost:5174",
           "FDE_OIDC_ISSUER": "http://localhost:8080/realms/fde", "FDE_OIDC_CLIENT_ID": "fde-workbench",
           "FDE_OIDC_CLIENT_SECRET": "", "FDE_OIDC_BACKCHANNEL_ISSUER": "",
           "FDE_S3_ENDPOINT": "http://127.0.0.1:59000", "FDE_S3_PUBLIC_ENDPOINT": "http://127.0.0.1:59000",
           "FDE_S3_BUCKET": "fde-local", "FDE_S3_ACCESS_KEY": "fde-local",
           "FDE_S3_SECRET_KEY": "fde-local-storage-secret",
           "FDE_EMAIL_DIGEST_ENABLED": "false", "FDE_MODEL_PROVIDERS_JSON": "{}",
           "FDE_COOKIE_SECURE": "false", "FDE_OIDC_REQUIRE_MFA": "false",
           "FDE_PARSER_MODE": "subprocess"}  # Only deterministic synthetic test files.
    logs = ROOT / ".local" / "browser-stack"
    logs.mkdir(parents=True, exist_ok=True, mode=0o700)
    processes, handles = [], []

    def run(args):
        subprocess.run(args, cwd=ROOT, env=env, check=True)

    try:
        run([sys.executable, "-m", "alembic", "upgrade", "head"])
        for label, command in (
            ("api-workers", [sys.executable, "tools/dev.py"]),
            ("web", ["npm", "run", "dev:web"]),
            ("portal", ["npm", "run", "dev:portal"]),
        ):
            handle = (logs / f"{label}.log").open("w")
            handles.append(handle)
            processes.append(subprocess.Popen(command, cwd=ROOT, env=env,
                                              stdout=handle, stderr=handle, start_new_session=True))
        for address in ("http://localhost:8000/health/ready", "http://localhost:8001/health/ready",
                        "http://localhost:5173", "http://localhost:5174"):
            deadline = time.monotonic() + 40
            while True:
                if any(process.poll() is not None for process in processes):
                    raise RuntimeError(f"An owned server exited; inspect {logs}")
                try:
                    with urlopen(address, timeout=2) as response:
                        if response.status == 200:
                            break
                except OSError:
                    pass
                if time.monotonic() >= deadline:
                    raise RuntimeError(f"Server did not become ready: {address}")
                time.sleep(0.25)
        run(["node", "tools/frontend/prepare-browser.mjs"])
        run(["node", "node_modules/@playwright/test/cli.js", "test", "tests/browser/workflow.spec.ts"])
        project = json.loads((ROOT / ".local/browser/project.json").read_text())
        env.update(FDE_E2E_PROJECT_URL=project["projectURL"],
                   FDE_E2E_STORAGE_STATE=".local/browser/internal.json")
        run(["node", "node_modules/@playwright/test/cli.js", "test",
             "tests/browser/upload-preview.spec.ts", "tests/browser/session-boundaries.spec.ts",
             "tests/browser/pdf-media.spec.ts", "tests/browser/message-recovery.spec.ts",
             "tests/browser/account-boundary.spec.ts"])
    finally:
        for process in reversed(processes):
            if process.poll() is None:
                os.killpg(process.pid, signal.SIGTERM)
        for process in processes:
            try:
                process.wait(timeout=12)
            except subprocess.TimeoutExpired:
                os.killpg(process.pid, signal.SIGKILL)
                process.wait()
        for handle in handles:
            handle.close()
        print(f"UI fixture database retained for inspection: {name}")


if __name__ == "__main__":
    main()

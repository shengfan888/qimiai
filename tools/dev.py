"""Supervise local API, dispatcher and worker; Ctrl-C shuts down only these children."""
import os
import signal
import subprocess
import sys
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]


def main():
    commands = [
        [sys.executable, "-m", "uvicorn", "fde.main:app", "--host", "127.0.0.1", "--port", "8000", "--no-access-log"],
        [sys.executable, "-m", "uvicorn", "fde.main:app", "--host", "127.0.0.1", "--port", "8001", "--no-access-log"],
        [sys.executable, "-m", "fde.notifications.dispatcher"],
        [sys.executable, "-m", "fde.processing.maintenance"],
        [sys.executable, "-m", "fde.processing.worker"],
        [sys.executable, "-m", "fde.processing.worker", "--queue", "maintenance"],
        [sys.executable, "-m", "fde.processing.worker", "--queue", "media"],
    ]
    env = {**os.environ, "FDE_COOKIE_SECURE": "false", "FDE_OIDC_REQUIRE_MFA": "false"}
    processes = []
    try:
        for command in commands:
            processes.append(subprocess.Popen(command, cwd=ROOT, env=env))
        while all(process.poll() is None for process in processes):
            time.sleep(0.5)
    except KeyboardInterrupt:
        pass
    finally:
        for process in processes:
            if process.poll() is None:
                process.send_signal(signal.SIGTERM)
        for process in processes:
            try:
                process.wait(timeout=10)
            except subprocess.TimeoutExpired:
                process.kill()


if __name__ == "__main__":
    main()

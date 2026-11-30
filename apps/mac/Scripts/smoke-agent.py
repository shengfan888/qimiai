#!/usr/bin/env python3
"""Isolated loopback process smoke. No real account, Keychain, TCC or installation."""
import datetime
import http.server
import json
import os
import pathlib
import signal
import sqlite3
import subprocess
import sys
import tempfile
import threading
import time
import uuid


def identifier():
    data = bytearray(uuid.uuid4().bytes)
    data[6] = (data[6] & 15) | 112
    return str(uuid.UUID(bytes=bytes(data)))


class Handler(http.server.BaseHTTPRequestHandler):
    polls = 0
    telemetry_attempts = 0

    def log_message(self, *_):
        pass

    def do_GET(self):
        if self.path.startswith("/v1/devices/") and self.path.endswith("/telemetry"):
            Handler.telemetry_attempts += 1
            # An unavailable telemetry endpoint must not stall ordinary work.
            self.send_error(503)
            return
        if self.path != "/v1/auth/me":
            self.send_error(404)
            return
        Handler.polls += 1
        data = b'{"kind":"internal"}'
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)


def main():
    binary = pathlib.Path(sys.argv[1] if len(sys.argv) > 1 else ".build/debug/fde-agent").resolve()
    server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler)
    thread = threading.Thread(target=server.serve_forever, daemon=True)
    thread.start()
    try:
        with tempfile.TemporaryDirectory(prefix="fde-agent-smoke-") as directory:
            root = pathlib.Path(directory).resolve()
            config = {
                "backendURL": f"http://127.0.0.1:{server.server_address[1]}",
                "accountID": identifier(), "deviceID": identifier(),
                "stateDirectory": (root / "state").as_uri(),
                "credentialService": "fde-isolated-process-smoke",
                "agentBundleID": "invalid.fixture.agent",
                "requireSignedIPC": False, "allowLoopbackHTTP": True,
                "developmentCredentialEnvironment": "FDE_AGENT_SMOKE_TOKEN",
                "developmentCredentialExpiresAt": (datetime.datetime.now(datetime.timezone.utc) + datetime.timedelta(hours=1)).strftime("%Y-%m-%dT%H:%M:%SZ"),
                "allowedObjectHosts": ["127.0.0.1"], "pollSeconds": 5, "pairings": []}
            config_path = root / "config.json"
            config_path.write_text(json.dumps(config))
            config_path.chmod(0o600)
            subprocess.run([str(binary), "--config", str(config_path), "--check-config"], check=True, capture_output=True)
            environment = dict(os.environ, FDE_AGENT_SMOKE_TOKEN="isolated-noncredential-fixture")
            legacy = pathlib.Path(sys.argv[2]).resolve() if len(sys.argv) > 2 else None
            if legacy:
                subprocess.run([str(legacy), "--config", str(config_path), "--status"], env=environment, check=True, capture_output=True)
                with sqlite3.connect(root / "state/state.sqlite") as database:
                    assert database.execute("PRAGMA user_version").fetchone()[0] == 2
            child = subprocess.Popen([str(binary), "--config", str(config_path), "--run"], env=environment, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
            try:
                deadline = time.monotonic() + 15
                while Handler.polls < 2 and child.poll() is None and time.monotonic() < deadline:
                    time.sleep(0.05)
                if Handler.polls < 2:
                    raise RuntimeError("Agent did not execute two independent background polls")
                assert Handler.telemetry_attempts == 1, "Telemetry missing or retried within 60 seconds"
                child.send_signal(signal.SIGTERM)
                output, error = child.communicate(timeout=5)
                if child.returncode:
                    raise RuntimeError(f"Agent exited {child.returncode}")
                with sqlite3.connect(root / "state/state.sqlite") as database:
                    assert database.execute("PRAGMA user_version").fetchone()[0] == 3
                    assert database.execute("SELECT count(*) FROM documents WHERE namespace='agent-checkpoints' AND key='shutdown'").fetchone()[0] == 1
                print("PASS: configuration check, two loopback background polls despite telemetry HTTP 503, one telemetry attempt, SIGTERM, durable shutdown checkpoint; no system registration or real credentials")
                if legacy:
                    blocked = subprocess.run([str(legacy), "--config", str(config_path), "--status"], env=environment, capture_output=True)
                    assert blocked.returncode != 0, "Schema 2 Agent unexpectedly opened schema 3"
                    print("PASS: actual previous Agent schema 2 -> current schema 3 migration; previous Agent refuses new state")
            finally:
                if child.poll() is None:
                    child.kill()
                    child.wait()
    finally:
        server.shutdown()
        server.server_close()


if __name__ == "__main__":
    main()

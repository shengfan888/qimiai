"""Dedicated internal parser launcher. Only this container receives the Docker socket."""
import base64
import binascii
import hmac
import json
import os
import re
import selectors
import shutil
import signal
import socket
import subprocess
import sys
import tempfile
import threading
import time
import uuid
from http.server import BaseHTTPRequestHandler, HTTPServer
from pathlib import Path
from socketserver import ThreadingMixIn

from protocol import (
    EXECUTION_SECONDS,
    FLAGS,
    IMAGE,
    MAX_BODY,
    MAX_INPUT,
    READ_SECONDS,
    SCRIPTS,
    TOKEN,
    Rejected,
    parser_arguments,
    request_name,
)

DOCKER = "/usr/local/bin/docker"
SPOOL = Path("/spool")
SCRIPT_ROOT = Path("/opt/fde-parser/scripts")
DOCKER_ENV = {"PATH": "/usr/local/bin:/usr/bin:/bin", "DOCKER_HOST": "unix:///var/run/docker.sock"}


def decode_request(payload):
    if not isinstance(payload, dict) or set(payload) != {"request_id", "kind", "arguments", "data_base64"}:
        raise Rejected()
    name = request_name(payload["request_id"])
    kind = payload["kind"]
    if not isinstance(kind, str):
        raise Rejected()
    arguments, maximum, limit = parser_arguments(kind, payload["arguments"])
    encoded = payload["data_base64"]
    if not isinstance(encoded, str) or len(encoded) > 4 * ((maximum + 2) // 3):
        raise Rejected("input_limit", 413)
    try:
        data = base64.b64decode(encoded, validate=True)
    except (ValueError, binascii.Error):
        raise Rejected() from None
    if len(data) > min(maximum, MAX_INPUT):
        raise Rejected("input_limit", 413)
    return name, kind, arguments, data, limit


def command(image, container, host_directory, kind, arguments):
    # No command field, image or mount path is accepted from an HTTP request.
    return [DOCKER, "run", "--rm", "--pull=never", "--name", container, *FLAGS,
            "--mount", f"type=bind,source={host_directory}/input,target=/input,readonly",
            "--mount", f"type=bind,source={host_directory}/{SCRIPTS[kind]},target=/parser.py,readonly",
            image, "python", "-I", "/parser.py", "/input/source", *arguments]


def bounded_output(process, limit, cancelled):
    deadline = time.monotonic() + EXECUTION_SECONDS
    output = bytearray()
    with selectors.DefaultSelector() as selector:
        selector.register(process.stdout, selectors.EVENT_READ)
        while selector.get_map():
            if cancelled.is_set():
                raise Rejected("parser_cancelled", 409)
            remaining = deadline - time.monotonic()
            if remaining <= 0:
                raise Rejected("parser_timeout", 504)
            for key, _ in selector.select(min(remaining, 0.1)):
                chunk = os.read(key.fileobj.fileno(), min(65536, limit - len(output) + 1))
                if not chunk:
                    selector.unregister(key.fileobj)
                    continue
                output.extend(chunk)
                if len(output) > limit:
                    raise Rejected("output_limit", 502)
        if cancelled.is_set():
            raise Rejected("parser_cancelled", 409)
        try:
            status = process.wait(timeout=max(0.01, deadline - time.monotonic()))
        except subprocess.TimeoutExpired:
            raise Rejected("parser_timeout", 504) from None
        if status:
            raise Rejected("parser_unavailable", 502)
    try:
        parsed = json.loads(output)
    except (ValueError, RecursionError):
        raise Rejected("invalid_parser_response", 502) from None
    if not isinstance(parsed, dict) or not isinstance(parsed.get("spans"), list):
        raise Rejected("invalid_parser_response", 502)
    if parsed.get("status") not in {"succeeded", "unsupported", "failed"}:
        raise Rejected("invalid_parser_response", 502)
    if parsed["status"] == "failed":
        # The existing scripts include exception text; do not transmit that text.
        return b'{"status":"failed","spans":[],"error":"parser_failed","warnings":[{"code":"original_retained"}]}'
    return bytes(output)


class Runner:
    def __init__(self, image, host_spool, *, spool=SPOOL, scripts=SCRIPT_ROOT):
        if not IMAGE.fullmatch(image) or not re.fullmatch(r"/(?:[A-Za-z0-9_-][A-Za-z0-9._-]*/)*[A-Za-z0-9_-][A-Za-z0-9._-]*", host_spool):
            raise Rejected("broker_configuration", 503)
        self.image, self.host_spool, self.spool, self.scripts = image, host_spool, spool, scripts
        self.lock = threading.Lock()
        self.active = {}
        self.cleanup_uncertain = False
        self.stopping = False

    def cancel(self, name):
        with self.lock:
            job = self.active.get(name)
            if job:
                job.set()

    def cancel_all(self):
        with self.lock:
            self.stopping = True
            for job in self.active.values():
                job.set()

    def run(self, name, kind, arguments, data, limit):
        cancelled = threading.Event()
        container = "fde-broker-" + uuid.uuid4().hex
        process = None
        directory = None
        with self.lock:
            if self.stopping:
                raise Rejected("parser_stopping", 503)
            if self.cleanup_uncertain:
                raise Rejected("parser_cleanup_unconfirmed", 503)
            if self.active:
                raise Rejected("parser_busy", 503)
            self.active[name] = cancelled
        try:
            directory = Path(tempfile.mkdtemp(prefix="job-", dir=self.spool))
            directory.chmod(0o755)
            source_dir = directory / "input"
            source_dir.mkdir(mode=0o755)
            (source_dir / "source").write_bytes(data)
            (source_dir / "source").chmod(0o444)
            script = directory / SCRIPTS[kind]
            script.write_bytes((self.scripts / SCRIPTS[kind]).read_bytes())
            script.chmod(0o444)
            if cancelled.is_set():
                raise Rejected("parser_cancelled", 409)
            process = subprocess.Popen(command(self.image, container,
                f"{self.host_spool}/{directory.name}", kind, arguments),
                stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
                env=DOCKER_ENV, start_new_session=True)
            return bounded_output(process, limit, cancelled)
        finally:
            creation_resolved = process is None
            if process is not None:
                exit_code = process.poll()
                creation_resolved = exit_code == 0
                if exit_code is None:
                    process.kill()
                try:
                    process.wait(timeout=2)
                except subprocess.TimeoutExpired:
                    pass
                if process.stdout:
                    process.stdout.close()
            # Only a server-generated exact container name can reach this command.
            clean = False
            try:
                removal = subprocess.run([DOCKER, "rm", "--force", container], stdin=subprocess.DEVNULL,
                    stdout=subprocess.DEVNULL, stderr=subprocess.PIPE, env=DOCKER_ENV,
                    timeout=5, check=False)
                # Nonzero or interrupted clients may leave create in flight at
                # the daemon. Only a successful run makes absence conclusive.
                clean = removal.returncode == 0 or (
                    creation_resolved
                    and b"No such container: " + container.encode() in removal.stderr)
            except (OSError, subprocess.TimeoutExpired):
                pass
            try:
                if directory is not None:
                    shutil.rmtree(directory)
            except OSError:
                clean = False
            finally:
                with self.lock:
                    self.active.pop(name, None)
                    self.cleanup_uncertain = not clean
            if not clean:
                print("parser_container_cleanup_unconfirmed", file=sys.stderr, flush=True)
                raise Rejected("parser_cleanup_unconfirmed", 503)


class BrokerServer(ThreadingMixIn, HTTPServer):
    daemon_threads = False
    block_on_close = True
    request_queue_size = 4

    def __init__(self, address, token, runner):
        if not TOKEN.fullmatch(token):
            raise Rejected("broker_configuration", 503)
        self.token, self.runner = token, runner
        self.connections = threading.BoundedSemaphore(4)
        self.parse_slot = threading.BoundedSemaphore(1)
        super().__init__(address, Handler)

    def process_request(self, request, client_address):
        if not self.connections.acquire(blocking=False):
            self.shutdown_request(request)
            return
        try:
            super().process_request(request, client_address)
        except BaseException:
            self.connections.release()
            raise

    def process_request_thread(self, request, client_address):
        try:
            super().process_request_thread(request, client_address)
        finally:
            self.connections.release()

    def handle_error(self, request, client_address):
        print("parser_broker_request_failed", file=sys.stderr, flush=True)


class Handler(BaseHTTPRequestHandler):
    server_version = "fde-parser-broker"
    sys_version = ""

    def setup(self):
        super().setup()
        self.connection.settimeout(READ_SECONDS)
        # An absolute deadline also stops a peer trickling headers or body bytes.
        self.read_timer = threading.Timer(READ_SECONDS, self.close_input)
        self.read_timer.daemon = True
        self.read_timer.start()

    def close_input(self):
        try:
            self.connection.shutdown(socket.SHUT_RDWR)
        except OSError:
            pass

    def finish(self):
        self.read_timer.cancel()
        super().finish()

    def log_message(self, *_):
        pass

    def send_error(self, code, message=None, explain=None):
        self.reply(code, b'{"error":"invalid_request"}')

    def reply(self, code, body):
        self.read_timer.cancel()
        self.close_connection = True
        self.connection.settimeout(5)
        try:
            self.send_response(code)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(body)))
            self.send_header("Cache-Control", "no-store")
            self.end_headers()
            self.wfile.write(body)
        except OSError:
            pass

    def authenticate(self):
        supplied = self.headers.get_all("Authorization", [])
        if len(supplied) != 1 or not hmac.compare_digest(supplied[0], "Bearer " + self.server.token):
            raise Rejected("unauthorized", 401)

    def body(self, maximum):
        lengths = self.headers.get_all("Content-Length", [])
        if (len(lengths) != 1 or not re.fullmatch(r"[0-9]{1,9}", lengths[0])
                or self.headers.get("Transfer-Encoding")
                or self.headers.get("Content-Type") != "application/json"):
            raise Rejected()
        length = int(lengths[0])
        if length > maximum:
            raise Rejected("input_limit", 413)
        data = self.rfile.read(length)
        self.read_timer.cancel()
        if len(data) != length:
            raise Rejected()
        try:
            return json.loads(data)
        except (ValueError, RecursionError):
            raise Rejected() from None

    def do_GET(self):
        try:
            self.authenticate()
            if self.path != "/healthz":
                raise Rejected("not_found", 404)
            if self.server.runner.cleanup_uncertain:
                raise Rejected("parser_cleanup_unconfirmed", 503)
            self.reply(200, b'{"ready":true}')
        except Rejected as error:
            self.reply(error.status, json.dumps({"error": error.code}).encode())

    def do_POST(self):
        acquired = False
        try:
            self.authenticate()
            if self.path == "/v1/cancel":
                data = self.body(512)
                if not isinstance(data, dict) or set(data) != {"request_id"}:
                    raise Rejected()
                self.server.runner.cancel(request_name(data["request_id"]))
                self.reply(200, b'{"cancel_requested":true}')
                return
            if self.path != "/v1/run":
                raise Rejected("not_found", 404)
            acquired = self.server.parse_slot.acquire(blocking=False)
            if not acquired:
                raise Rejected("parser_busy", 503)
            request = decode_request(self.body(MAX_BODY))
            self.reply(200, self.server.runner.run(*request))
        except Rejected as error:
            self.reply(error.status, json.dumps({"error": error.code}).encode())
        except (OSError, ValueError, TypeError):
            self.reply(503, b'{"error":"parser_unavailable"}')
        finally:
            if acquired:
                self.server.parse_slot.release()


def main():
    try:
        runner = Runner(os.environ["FDE_PARSER_IMAGE"], os.environ["FDE_PARSER_SPOOL_HOST"])
        if not SPOOL.is_dir() or SPOOL.is_symlink():
            raise Rejected("broker_configuration", 503)
        SPOOL.chmod(0o700)
        server = BrokerServer(("0.0.0.0", 8089), os.environ["FDE_PARSER_BROKER_TOKEN"], runner)
        def stop(*_):
            runner.cancel_all()
            threading.Thread(target=server.shutdown, daemon=True).start()
        signal.signal(signal.SIGTERM, stop)
        signal.signal(signal.SIGINT, stop)
        try:
            server.serve_forever(poll_interval=0.2)
        finally:
            runner.cancel_all()
            server.server_close()
        return 0
    except (KeyError, OSError, Rejected):
        print("parser_broker_configuration_failed", file=sys.stderr)
        return 1


if __name__ == "__main__":
    raise SystemExit(main())

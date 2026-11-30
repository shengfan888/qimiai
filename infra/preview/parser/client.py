"""Accept only sandbox.py's fixed commands; never forward local mount paths."""
import base64
import http.client
import ipaddress
import json
import os
import re
import stat
import sys
from pathlib import Path
from urllib.parse import urlsplit

from protocol import (
    CLIENT_SECONDS,
    FLAGS,
    IMAGE,
    MAX_BODY,
    MAX_OUTPUT,
    SCRIPTS,
    TOKEN,
    Rejected,
    parser_arguments,
    request_name,
)

CONFIG_PATH = "/run/secrets/fde-parser-client.json"
SCRIPT_ROOT = Path("/app/apps/api/fde/ingestion")


def load_config(path=CONFIG_PATH):
    fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
    with os.fdopen(fd, "rb") as handle:
        info = os.fstat(handle.fileno())
        if (not stat.S_ISREG(info.st_mode) or info.st_mode & 0o077
                or info.st_uid not in {0, os.geteuid()} or info.st_size > 8192):
            raise Rejected("client_configuration", 503)
        config = json.loads(handle.read(8193))
    if (not isinstance(config, dict) or set(config) != {"broker_url", "token", "parser_image"}
            or not isinstance(config["broker_url"], str) or len(config["broker_url"]) > 512
            or not isinstance(config["token"], str) or not TOKEN.fullmatch(config["token"])
            or not isinstance(config["parser_image"], str) or not IMAGE.fullmatch(config["parser_image"])):
        raise Rejected("client_configuration", 503)
    url = urlsplit(config["broker_url"])
    if (url.scheme != "http" or not url.hostname or url.username or url.password
            or url.path not in {"", "/"} or url.query or url.fragment or not url.port):
        raise Rejected("client_configuration", 503)
    try:
        address = ipaddress.ip_address(url.hostname)
        allowed = address.is_private or address.is_loopback
    except ValueError:
        # A single Docker service name, never an externally qualified hostname.
        allowed = bool(re.fullmatch(r"[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?", url.hostname))
    if not allowed:
        raise Rejected("client_configuration", 503)
    return config


def read_source(directory, maximum):
    path = Path(directory)
    if (path.parent != Path("/tmp") or not re.fullmatch(r"fde-parse-[a-z0-9_]{8}", path.name)
            or str(path) != directory):
        raise Rejected("command_denied")
    fd = os.open(path, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
    try:
        info = os.fstat(fd)
        if info.st_uid != os.geteuid() or stat.S_IMODE(info.st_mode) != 0o755:
            raise Rejected("command_denied")
        source = os.open("source", os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK, dir_fd=fd)
        with os.fdopen(source, "rb") as handle:
            info = os.fstat(handle.fileno())
            if (not stat.S_ISREG(info.st_mode) or info.st_uid != os.geteuid()
                    or info.st_nlink != 1 or stat.S_IMODE(info.st_mode) != 0o444):
                raise Rejected("command_denied")
            if info.st_size > maximum:
                raise Rejected("input_limit", 413)
            data = handle.read(maximum + 1)
            if len(data) > maximum:
                raise Rejected("input_limit", 413)
            return data
    finally:
        os.close(fd)


def make_request(argv, config):
    if not argv or len(argv) > 32 or any(not isinstance(v, str) or len(v) > 4096 for v in argv):
        raise Rejected("command_denied")
    if argv[:2] == ["rm", "--force"] and len(argv) == 3:
        return "/v1/cancel", {"request_id": request_name(argv[2])}, 512
    if len(argv) < 4 or argv[:3] != ["run", "--rm", "--name"]:
        raise Rejected("command_denied")
    name = request_name(argv[3])
    start = 4 + len(FLAGS)
    if argv[4:start] != FLAGS:
        raise Rejected("command_denied")
    tail = argv[start:]
    if (len(tail) < 10 or tail[0] != "--mount" or tail[2] != "--mount"
            or tail[4] != config["parser_image"]
            or tail[5:9] != ["python", "-I", "/parser.py", "/input/source"]):
        raise Rejected("command_denied")
    source = re.fullmatch(r"type=bind,source=([^,]+),target=/input,readonly", tail[1])
    scripts = {f"type=bind,source={SCRIPT_ROOT / file},target=/parser.py,readonly": kind
               for kind, file in SCRIPTS.items()}
    if source is None or tail[3] not in scripts:
        raise Rejected("command_denied")
    kind = scripts[tail[3]]
    arguments, maximum, output_limit = parser_arguments(kind, tail[9:])
    data = read_source(source[1], maximum)
    return "/v1/run", {"request_id": name, "kind": kind, "arguments": arguments,
                       "data_base64": base64.b64encode(data).decode("ascii")}, output_limit


def call_broker(config, endpoint, payload, output_limit):
    body = json.dumps(payload, separators=(",", ":")).encode("utf-8")
    if len(body) > MAX_BODY:
        raise Rejected("input_limit", 413)
    url = urlsplit(config["broker_url"])
    connection = http.client.HTTPConnection(url.hostname, url.port,
                                           timeout=10 if endpoint == "/v1/cancel" else CLIENT_SECONDS)
    try:
        connection.request("POST", endpoint, body=body,
            headers={"Authorization": "Bearer " + config["token"], "Content-Type": "application/json"})
        response = connection.getresponse()
        # Errors never copy broker data, Docker logs, submitted text or credentials.
        if response.status != 200:
            raise Rejected("parser_broker_unavailable", 503)
        if response.getheader("Content-Type") != "application/json":
            raise Rejected("invalid_broker_response", 502)
        length = response.getheader("Content-Length", "")
        if not length.isdigit() or int(length) > min(output_limit, MAX_OUTPUT):
            raise Rejected("output_limit", 502)
        result = response.read(int(length) + 1)
        if len(result) != int(length):
            raise Rejected("invalid_broker_response", 502)
        return result
    finally:
        connection.close()


def main(argv=None, config_path=CONFIG_PATH):
    try:
        config = load_config(config_path)
        endpoint, payload, limit = make_request(sys.argv[1:] if argv is None else argv, config)
        result = call_broker(config, endpoint, payload, limit)
        if endpoint == "/v1/run":
            sys.stdout.buffer.write(result)
        return 0
    except (Rejected, OSError, ValueError, TypeError, http.client.HTTPException):
        print("isolated_parser_broker_request_failed", file=sys.stderr)
        return 1


if __name__ == "__main__":
    raise SystemExit(main())

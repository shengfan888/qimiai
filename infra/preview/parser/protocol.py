"""Small, closed protocol shared by the local Docker shim and parser broker."""
import json
import re

MAX_INPUT = 50 * 1024**2
MAX_CHARS = 1_000_000
MAX_BODY = 4 * ((MAX_INPUT + 2) // 3) + 4096
MAX_OUTPUT = 24 * 1024**2
EXECUTION_SECONDS = 45
CLIENT_SECONDS = 55
READ_SECONDS = 10
NAME = re.compile(r"fde-parser-[0-9a-f]{32}\Z")
TOKEN = re.compile(r"[A-Za-z0-9_-]{43,128}\Z")
IMAGE = re.compile(r"(?:sha256:|[A-Za-z0-9][A-Za-z0-9._:/-]*@sha256:)[0-9a-f]{64}\Z")
FLAGS = ["--network=none", "--memory=256m", "--cpus=1", "--pids-limit=32", "--read-only",
         "--cap-drop=ALL", "--security-opt=no-new-privileges", "--user=65534:65534",
         "--tmpfs=/tmp:rw,noexec,nosuid,size=16m"]
SCRIPTS = {"parse": "parser.py", "pdf-render": "pdf_renderer.py"}


class Rejected(Exception):
    def __init__(self, code="invalid_request", status=400):
        super().__init__(code)
        self.code = code
        self.status = status


def request_name(value):
    if not isinstance(value, str) or not NAME.fullmatch(value):
        raise Rejected()
    return value


def parser_arguments(kind, arguments):
    if (kind not in SCRIPTS or not isinstance(arguments, list)
            or any(not isinstance(v, str) or len(v) > 2048 for v in arguments)):
        raise Rejected()
    if kind == "parse":
        if (len(arguments) != 3 or not re.fullmatch(r"(?:\.[a-z0-9_-]{1,32})?", arguments[0])
                or any(not re.fullmatch(r"[1-9][0-9]{0,8}", v) for v in arguments[1:])):
            raise Rejected()
        maximum, characters = map(int, arguments[1:])
        if maximum > MAX_INPUT or characters > MAX_CHARS:
            raise Rejected("input_limit", 413)
        return arguments, maximum, characters * 8 + 2 * 1024**2
    if len(arguments) != 1:
        raise Rejected()
    try:
        pages = json.loads(arguments[0])
    except (ValueError, RecursionError):
        raise Rejected() from None
    if pages is not None and (not isinstance(pages, list) or len(pages) > 20
            or any(type(page) is not int or not 1 <= page <= 1000 for page in pages)
            or len(set(pages)) != len(pages)):
        raise Rejected()
    return [json.dumps(pages, separators=(",", ":"))], MAX_INPUT, MAX_OUTPUT

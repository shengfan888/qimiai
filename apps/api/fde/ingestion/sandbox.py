import json
import os
import shutil
import subprocess
import sys
import tempfile
import uuid
from pathlib import Path

from fde.core.config import settings

try:
    import resource
except ModuleNotFoundError:
    resource = None


def _development_limits():
    if resource is None:
        raise RuntimeError("Development parser resource limits are unavailable")
    resource.setrlimit(resource.RLIMIT_CPU, (30, 30))
    resource.setrlimit(resource.RLIMIT_FSIZE, (2 * 1024**2, 2 * 1024**2))
    resource.setrlimit(resource.RLIMIT_NOFILE, (64, 64))
    # Address-space limits are not portable on macOS; Docker is the production boundary.
    if sys.platform == "linux":
        resource.setrlimit(resource.RLIMIT_AS, (512 * 1024**2, 512 * 1024**2))


def _run(data: bytes, filename: str, *, script="parser.py", arguments=None, output_limit=None):
    maximum = getattr(settings, "parser_max_bytes", 50 * 1024**2)
    max_chars = getattr(settings, "parser_max_output_chars", 1000000)
    if len(data) > maximum:
        return {"status": "failed", "spans": [], "error": "input_size_limit", "warnings": [{"code": "original_retained"}]}
    mode = getattr(settings, "parser_mode", "docker")
    if mode not in {"docker", "subprocess"}:
        return {"status": "unavailable", "spans": [], "error": "parser_not_configured"}
    if mode == "subprocess" and resource is None:
        return {"status": "unavailable", "spans": [], "error": "parser_resource_limits_unavailable",
                "warnings": [{"code": "original_retained"}]}
    if mode == "docker" and not shutil.which("docker"):
        return {"status": "unavailable", "spans": [], "error": "isolated_parser_container_unavailable"}
    suffix = Path(filename).suffix.lower()
    parser = Path(__file__).with_name(script).resolve()
    extra = arguments if arguments is not None else [suffix, str(maximum), str(max_chars)]
    with tempfile.TemporaryDirectory(prefix="fde-parse-") as temporary:
        directory = Path(temporary)
        directory.chmod(0o755)
        source = directory / "source"
        source.write_bytes(data)
        source.chmod(0o444)
        container_name = "fde-parser-" + uuid.uuid4().hex
        if mode == "docker":
            command = ["docker", "run", "--rm", "--name", container_name, "--network=none", "--memory=256m", "--cpus=1",
                       "--pids-limit=32", "--read-only", "--cap-drop=ALL",
                       "--security-opt=no-new-privileges", "--user=65534:65534",
                       "--tmpfs=/tmp:rw,noexec,nosuid,size=16m",
                       "--mount", f"type=bind,source={directory},target=/input,readonly",
                       "--mount", f"type=bind,source={parser},target=/parser.py,readonly",
                       getattr(settings, "parser_image", "fde-parser:local"),
                       "python", "-I", "/parser.py", "/input/source", *extra]
            isolation = "container_no_network"
        else:
            command = [sys.executable, "-I", str(parser), str(source), *extra]
            isolation = "development_subprocess_not_network_isolated"
        try:
            result = subprocess.run(command, capture_output=True, timeout=getattr(settings, "parser_timeout_seconds", 60),
                                    check=False, cwd=temporary,
                                    env={"PATH": os.environ.get("PATH", "/usr/bin:/bin"), "PYTHONDONTWRITEBYTECODE": "1"},
                                    preexec_fn=_development_limits if mode == "subprocess" else None)
            if result.returncode != 0:
                return {"status": "unavailable" if mode == "docker" else "failed", "spans": [],
                        "error": "parser_process_failed", "isolation": isolation}
            if len(result.stdout) > (output_limit or max_chars * 8 + 2 * 1024**2):
                return {"status": "failed", "spans": [], "error": "parser_output_limit", "isolation": isolation}
            parsed = json.loads(result.stdout)
            if not isinstance(parsed, dict) or not isinstance(parsed.get("spans"), list):
                raise ValueError("invalid parser response")
            parsed["isolation"] = isolation
            return parsed
        except subprocess.TimeoutExpired:
            return {"status": "failed", "spans": [], "error": "parser_timeout", "isolation": isolation}
        except (OSError, ValueError):
            return {"status": "failed", "spans": [], "error": "invalid_parser_response", "isolation": isolation}
        finally:
            if mode == "docker":
                # A timed-out Docker client does not stop its daemon-owned container.
                try:
                    subprocess.run(["docker", "rm", "--force", container_name], capture_output=True,
                                   check=False, timeout=10)
                except (OSError, subprocess.TimeoutExpired):
                    pass


def run_parser(data: bytes, filename: str):
    return _run(data, filename)


def run_pdf_renderer(data: bytes, pages=None):
    return _run(data, "source.pdf", script="pdf_renderer.py", arguments=[json.dumps(pages)],
                output_limit=24 * 1024**2)

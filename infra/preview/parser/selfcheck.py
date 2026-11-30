"""One local protocol check. Uses loopback HTTP and fake Docker execution, never a daemon."""
import base64
import contextlib
import http.client
import io
import json
import secrets
import subprocess
import sys
import tempfile
import threading
import unittest
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import Mock, patch

import broker
import client
from protocol import FLAGS, MAX_BODY, MAX_INPUT, Rejected

IMAGE = "sha256:" + "1" * 64  # Fixture only, never submitted to Docker.
NAME = "fde-parser-" + "2" * 32


def sandbox_command(directory, script="parser.py", arguments=None):
    return ["run", "--rm", "--name", NAME, *FLAGS,
        "--mount", f"type=bind,source={directory},target=/input,readonly",
        "--mount", f"type=bind,source=/app/apps/api/fde/ingestion/{script},target=/parser.py,readonly",
        IMAGE, "python", "-I", "/parser.py", "/input/source",
        *(arguments if arguments is not None else [".txt", str(MAX_INPUT), "1000000"])]


class ProtocolCheck(unittest.TestCase):
    def test_fixed_commands_and_paths(self):
        with tempfile.TemporaryDirectory(prefix="fde-parse-", dir="/tmp") as temporary:
            directory = Path(temporary)
            directory.chmod(0o755)
            source = directory / "source"
            source.write_bytes(b"hello")
            source.chmod(0o444)
            argv = sandbox_command(temporary)
            endpoint, payload, _ = client.make_request(argv, {"parser_image": IMAGE})
            self.assertEqual(endpoint, "/v1/run")
            self.assertEqual(broker.decode_request(payload)[3], b"hello")
            self.assertNotIn(temporary, json.dumps(payload))
            self.assertNotIn("image", payload)
            self.assertEqual(client.make_request(sandbox_command(temporary, "pdf_renderer.py", ["[1,2]"]),
                {"parser_image": IMAGE})[1]["kind"], "pdf-render")
            mutations = [
                ["exec", "api", "sh"], ["rm", "--force", "api"],
                [*argv, "--privileged"],
                ["--network=host" if value == "--network=none" else value for value in argv],
                ["evil:latest" if value == IMAGE else value for value in argv],
                [value.replace(temporary, "/etc") for value in argv],
                [value.replace("/app/apps/api/fde/ingestion/parser.py", "/tmp/evil.py") for value in argv],
                sandbox_command(temporary, arguments=[".txt", "2", "100"]),
            ]
            for forged in mutations:
                with self.subTest(forged=forged), self.assertRaises(Rejected):
                    client.make_request(forged, {"parser_image": IMAGE})
            source.unlink()
            source.symlink_to("/etc/hosts")
            with self.assertRaises(OSError):
                client.make_request(argv, {"parser_image": IMAGE})
        oversized = {"request_id": NAME, "kind": "parse", "arguments": [".txt", "1", "100"],
                     "data_base64": base64.b64encode(b"123").decode()}
        with self.assertRaises(Rejected):
            broker.decode_request(oversized)
        with self.assertRaises(Rejected):
            broker.decode_request({**oversized, "source": "/etc/passwd"})

    def test_real_http_protocol_and_single_admission(self):
        class FakeRunner:
            cleanup_uncertain = False
            def __init__(self):
                self.entered = threading.Event()
                self.release = threading.Event()
                self.release.set()
                self.calls = []
            def run(self, *values):
                self.calls.append(values)
                self.entered.set()
                if not self.release.wait(3):
                    raise Rejected("fixture_timeout", 504)
                return b'{"status":"succeeded","spans":[]}'
            def cancel(self, name):
                self.release.set()
        runner, token = FakeRunner(), secrets.token_urlsafe(32)
        server = broker.BrokerServer(("127.0.0.1", 0), token, runner)
        serving = threading.Thread(target=server.serve_forever)
        serving.start()
        config = {"broker_url": f"http://127.0.0.1:{server.server_port}", "token": token, "parser_image": IMAGE}
        try:
            with tempfile.TemporaryDirectory(prefix="fde-parse-", dir="/tmp") as temporary:
                directory = Path(temporary)
                directory.chmod(0o755)
                (directory / "source").write_bytes(b"hello")
                (directory / "source").chmod(0o444)
                config_file = directory / "config.json"
                config_file.write_text(json.dumps(config))
                config_file.chmod(0o400)
                self.assertEqual(client.load_config(config_file), config)
                config_file.chmod(0o644)
                with self.assertRaises(Rejected):
                    client.load_config(config_file)
                endpoint, payload, limit = client.make_request(sandbox_command(temporary), config)
                result = client.call_broker(config, endpoint, payload, limit)
                self.assertEqual(json.loads(result)["status"], "succeeded")
                self.assertEqual(runner.calls[-1][3], b"hello")
                with self.assertRaises(Rejected):
                    client.call_broker({**config, "token": "0" * 43}, endpoint, payload, limit)
                with self.assertRaises(Rejected):
                    client.call_broker(config, endpoint, {**payload, "image": "evil"}, limit)
                connection = http.client.HTTPConnection("127.0.0.1", server.server_port, timeout=3)
                connection.request("POST", "/v1/run", body=b"{}", headers={"Authorization": "Bearer " + token,
                    "Content-Type": "application/json", "Content-Length": str(MAX_BODY + 1)})
                self.assertEqual(connection.getresponse().status, 413)
                connection.close()
                runner.entered.clear()
                runner.release.clear()
                results = []
                active = threading.Thread(target=lambda: results.append(client.call_broker(config, endpoint, payload, limit)))
                active.start()
                self.assertTrue(runner.entered.wait(2))
                with self.assertRaises(Rejected):
                    client.call_broker(config, endpoint, payload, limit)
                self.assertTrue(json.loads(client.call_broker(config, "/v1/cancel", {"request_id": NAME}, 512))["cancel_requested"])
                active.join(3)
                self.assertFalse(active.is_alive())
                self.assertEqual(len(results), 1)
                self.assertEqual(len(runner.calls), 2)
        finally:
            runner.release.set()
            server.shutdown()
            server.server_close()
            serving.join(3)

    def test_fixed_launcher_limits_and_cleanup(self):
        real_popen = subprocess.Popen
        calls = []
        def launch(command, **_):
            calls.append(command)
            return real_popen([sys.executable, "-c", 'print(\'{"status":"succeeded","spans":[]}\')'],
                stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
        def remove(command, **_):
            calls.append(command)
            return SimpleNamespace(returncode=0, stderr=b"")
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            spool, scripts = root / "spool", root / "scripts"
            spool.mkdir()
            scripts.mkdir()
            (scripts / "parser.py").write_text("# immutable fixture script\n")
            runner = broker.Runner(IMAGE, "/srv/parser-spool", spool=spool, scripts=scripts)
            with patch.object(broker.subprocess, "Popen", side_effect=launch), patch.object(broker.subprocess, "run", side_effect=remove):
                result = runner.run(NAME, "parse", [".txt", str(MAX_INPUT), "100"], b"hello", 4096)
            self.assertEqual(json.loads(result)["status"], "succeeded")
            self.assertEqual(list(spool.iterdir()), [])
            self.assertFalse(runner.active)
            run, removal = calls
            self.assertIn("--pull=never", run)
            for flag in FLAGS:
                self.assertIn(flag, run)
            self.assertEqual(run[run.index("--name") + 1], removal[-1])
            self.assertNotEqual(removal[-1], NAME)
            self.assertEqual(removal[:3], [broker.DOCKER, "rm", "--force"])
            with patch.object(broker.subprocess, "Popen", side_effect=launch), patch.object(broker.subprocess, "run", side_effect=remove):
                with self.assertRaises(Rejected) as rejected:
                    runner.run(NAME, "parse", [".txt", str(MAX_INPUT), "100"], b"hello", 4)
                self.assertEqual(rejected.exception.code, "output_limit")
            self.assertEqual(list(spool.iterdir()), [])
            with patch.object(broker.subprocess, "Popen", side_effect=launch), patch.object(broker.subprocess, "run", side_effect=OSError), contextlib.redirect_stderr(io.StringIO()):
                with self.assertRaises(Rejected):
                    runner.run(NAME, "parse", [".txt", str(MAX_INPUT), "100"], b"hello", 4096)
            self.assertTrue(runner.cleanup_uncertain)
            with self.assertRaises(Rejected):
                runner.run(NAME, "parse", [".txt", str(MAX_INPUT), "100"], b"hello", 4096)

    def test_unconfirmed_run_absence_does_not_acknowledge_cleanup(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            spool, scripts = root / "spool", root / "scripts"
            spool.mkdir()
            scripts.mkdir()
            (scripts / "parser.py").write_text("# immutable fixture script\n")
            for exit_code in [0, None, 125]:
                with self.subTest(exit_code=exit_code):
                    runner = broker.Runner(IMAGE, "/srv/parser-spool", spool=spool, scripts=scripts)
                    process = SimpleNamespace(stdout=io.BytesIO(), kill=Mock(), wait=Mock(return_value=exit_code),
                        poll=Mock(return_value=exit_code))
                    def missing(command, **_):
                        return SimpleNamespace(returncode=1,
                            stderr=b"Error response from daemon: No such container: " + command[-1].encode())
                    with patch.object(broker.subprocess, "Popen", return_value=process) as launch, \
                            patch.object(broker.subprocess, "run", side_effect=missing), \
                            patch.object(broker, "bounded_output", return_value=b'{"status":"succeeded","spans":[]}',
                                side_effect=Rejected("parser_unavailable", 502) if exit_code != 0 else None), \
                            contextlib.redirect_stderr(io.StringIO()):
                        if exit_code != 0:
                            with self.assertRaises(Rejected) as rejected:
                                runner.run(NAME, "parse", [".txt", str(MAX_INPUT), "100"], b"hello", 4096)
                            self.assertEqual(rejected.exception.code, "parser_cleanup_unconfirmed")
                            if exit_code is None:
                                process.kill.assert_called_once()
                            else:
                                process.kill.assert_not_called()
                            self.assertTrue(runner.cleanup_uncertain)
                            with self.assertRaises(Rejected):
                                runner.run(NAME, "parse", [".txt", str(MAX_INPUT), "100"], b"hello", 4096)
                            self.assertEqual(launch.call_count, 1)
                        else:
                            self.assertEqual(json.loads(runner.run(NAME, "parse",
                                [".txt", str(MAX_INPUT), "100"], b"hello", 4096))["status"], "succeeded")
                            process.kill.assert_not_called()
                            self.assertFalse(runner.cleanup_uncertain)
                    self.assertEqual(list(spool.iterdir()), [])


if __name__ == "__main__":
    unittest.main(verbosity=2)

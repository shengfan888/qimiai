#!/usr/bin/env python3
"""Two synthetic devices against an Owner-provisioned isolated loopback backend.

Input is a private fixture JSON; token/config contents are never printed. This
does not test browser enrollment, Keychain, two physical Macs, TCC or Vibe42.
"""
import datetime
import hashlib
import json
import os
import pathlib
import subprocess
import sys
import time
import urllib.error
import urllib.parse
import urllib.request


class NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, *_):
        return None


def main():
    fixture_path = pathlib.Path(sys.argv[1]).resolve()
    fixture = json.loads(fixture_path.read_text())
    parsed = urllib.parse.urlparse(fixture["origin"])
    assert parsed.hostname in {"127.0.0.1", "localhost", "::1"}
    binary = pathlib.Path(sys.argv[2] if len(sys.argv) > 2 else ".build/debug/fde-agent").resolve()
    opener = urllib.request.build_opener(NoRedirect())
    root = pathlib.Path(fixture["root"]).resolve()
    state_file = root / "transfer-smoke-checkpoint.json"
    checkpoint = json.loads(state_file.read_text()) if state_file.exists() else {"phase": 0, "cycles": [0, 0]}
    initial = "FDE 合成验收：初始版本。\n".encode()
    changed = "FDE 合成验收：第二设备修改。\n".encode()
    configs = []
    files = []
    last_status = [None, None]
    expiry = datetime.datetime.fromisoformat(fixture["expires_at"].replace("Z", "+00:00")).strftime("%Y-%m-%dT%H:%M:%SZ")

    def save():
        state_file.write_text(json.dumps(checkpoint))
        state_file.chmod(0o600)

    def get(path):
        request = urllib.request.Request(fixture["origin"] + "/v1/" + path, headers={"Authorization": "Bearer " + fixture["devices"][0]["token"]})
        try:
            with opener.open(request, timeout=15) as response:
                return json.load(response)
        except urllib.error.HTTPError as error:
            raise RuntimeError(f"Fixture read failed: HTTP {error.code}") from None

    def assets():
        return get("projects/" + fixture["project_id"] + "/assets")["items"]

    def version_count():
        asset = next(value for value in assets() if value["path"] == "资料.txt")
        return len(get("assets/" + asset["id"] + "/versions")["items"])

    for index, device in enumerate(fixture["devices"]):
        directory = pathlib.Path(device["directory"]).resolve()
        managed = pathlib.Path(device["managed_directory"]).resolve()
        state = pathlib.Path(device["state_directory"]).resolve()
        for path in (directory, managed, state):
            assert path.is_relative_to(root)
            path.mkdir(parents=True, exist_ok=True)
        config = {
            "backendURL": fixture["origin"], "accountID": fixture["account_id"], "deviceID": device["device_id"],
            "stateDirectory": state.as_uri(), "credentialService": "fde-isolated-real-api-smoke",
            "agentBundleID": "invalid.fixture.agent", "requireSignedIPC": False,
            "allowLoopbackHTTP": True, "developmentCredentialEnvironment": "FDE_SYNTHETIC_DEVICE_TOKEN",
            "developmentCredentialExpiresAt": expiry, "allowedObjectHosts": fixture["object_hosts"], "pollSeconds": 5,
            "pairings": [{"projectID": fixture["project_id"], "directory": directory.as_uri(), "managedDirectory": managed.as_uri(),
                          "mode": "bidirectional", "policy": {"selectedPrefixes": [], "ignoredPrefixes": [], "extensions": ["txt"]}}]}
        config_path = root / f"agent-{index + 1}.json"
        config_path.write_text(json.dumps(config))
        config_path.chmod(0o600)
        configs.append(config_path)
        files.append(directory / "资料.txt")

    if checkpoint["phase"] <= 1 and files[0].exists():
        # The Owner may provision the synthetic source along with the private fixture.
        initial = files[0].read_bytes()
        digest = hashlib.sha256(initial).hexdigest()
        assert checkpoint.get("initial_sha256", digest) == digest
        checkpoint["initial_sha256"] = digest
        save()

    def cycle(index):
        environment = dict(os.environ, FDE_SYNTHETIC_DEVICE_TOKEN=fixture["devices"][index]["token"])
        result = subprocess.run([str(binary), "--config", str(configs[index]), "--once"], env=environment, capture_output=True, timeout=35)
        checkpoint["cycles"][index] += 1
        save()
        if result.returncode not in (0, 1):
            raise RuntimeError("Agent process terminated unexpectedly")
        if result.returncode == 0:
            last_status[index] = json.loads(result.stdout.decode().splitlines()[-1])
        # A queued async verification may make --once return 1. Inspect queue and
        # backend state on the next cycle, retaining the original idempotency keys.
        return result.returncode

    def drive(index, accepted):
        for _ in range(8):
            code = cycle(index)
            if code == 0 and last_status[index]["pending"] == 0 and accepted():
                return
            time.sleep(2.2)
        raise RuntimeError(f"Logical device {index + 1} did not converge; inspect its private durable state")

    if checkpoint["phase"] == 0:
        if files[0].exists():
            assert files[0].read_bytes() == initial
        else:
            files[0].write_bytes(initial)
        drive(0, lambda: any(value["path"] == "资料.txt" for value in assets()))
        assert version_count() == 1
        checkpoint["phase"] = 1; save()
    if checkpoint["phase"] == 1:
        drive(1, lambda: files[1].exists() and files[1].read_bytes() == initial)
        checkpoint["phase"] = 2; save()
    if checkpoint["phase"] == 2:
        files[1].write_bytes(changed)
        drive(1, lambda: version_count() == 2)
        checkpoint["phase"] = 3; save()
    if checkpoint["phase"] == 3:
        drive(0, lambda: files[0].read_bytes() == changed)
        checkpoint["phase"] = 4; save()
    if checkpoint["phase"] == 4:
        assert cycle(0) == 0
        assert cycle(1) == 0
        assert all(status["pending"] == 0 for status in last_status)
        assert version_count() == 2
        checkpoint["phase"] = 5; save()
    print(json.dumps({"result": "PASS", "logical_devices": 2, "physical_hosts": 1,
                      "versions": version_count(), "file_hashes_equal": hashlib.sha256(files[0].read_bytes()).digest() == hashlib.sha256(files[1].read_bytes()).digest(),
                      "cycles": checkpoint["cycles"], "browser_enrollment_tested": False,
                      "keychain_writes": False, "capture_started": False, "service_installed": False}, ensure_ascii=False))


if __name__ == "__main__":
    main()

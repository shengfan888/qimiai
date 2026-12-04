import argparse
import json
import shutil
import subprocess
import tempfile
from pathlib import Path

from export_bridge_contracts import export as export_bridge
from fde.core.contract_checks import root_fields, validate_contract
from fde.core.openapi import METHODS
from fde.main import app
from fde.notifications.responses import EventEnvelopeOutput

ROOT = Path(__file__).resolve().parents[1]
def event_schema():
    schema = EventEnvelopeOutput.model_json_schema(ref_template="#/$defs/{model}")
    return {"$schema": "https://json-schema.org/draft/2020-12/schema", **schema}


def check_typescript(spec):
    """Compile field probes against the actual generated paths, using the locked local compiler."""
    compiler = ROOT / "contracts/typescript/node_modules/typescript/bin/tsc"
    node = shutil.which("node")
    if not compiler.exists() or node is None:
        raise SystemExit("TypeScript compiler missing: run npm ci in contracts/typescript")
    probes = ['import type { paths } from "../contracts/typescript/schema";',
        'type Assert<T extends true> = T;',
        'type IsAny<T> = 0 extends (1 & T) ? true : false;',
        'type Keys<T> = T extends unknown ? keyof T : never;']
    number = 0
    for path, methods in spec["paths"].items():
        for method, operation in methods.items():
            if method not in METHODS:
                continue
            for code, response in operation["responses"].items():
                media = response.get("content", {}).get("application/json")
                if not code.startswith("2") or not media:
                    continue
                number += 1
                fields = root_fields(spec, media["schema"])
                response_type = f'paths[{json.dumps(path)}][{json.dumps(method)}]["responses"][{code}]["content"]["application/json"]'
                keys = " | ".join(json.dumps(key) for key in sorted(fields))
                probes.extend([f'type Response{number} = {response_type};',
                    f'type Typed{number} = Assert<IsAny<Response{number}> extends false ? true : false>;',
                    f'type Fields{number} = Assert<({keys}) extends Keys<Response{number}> ? true : false>;'])
    with tempfile.NamedTemporaryFile(mode="w", encoding="utf-8", suffix=".ts", prefix="contract-probe-", dir=ROOT / "tests", delete=False) as probe:
        probe.write("\n".join(probes) + "\n")
    try:
        subprocess.run([node, str(compiler), "--noEmit", "--strict", "--skipLibCheck", "--lib", "ES2022,DOM", probe.name],
                       cwd=ROOT, check=True)
    finally:
        Path(probe.name).unlink(missing_ok=True)
    print(f"Generated TypeScript exposes declared business fields for {number} JSON responses")


def export(check=False, typescript=False):
    spec = app.openapi()
    evidence = validate_contract(spec)
    for name, data in (("openapi.json", spec), ("event.schema.json", event_schema())):
        path = ROOT / "contracts" / name
        content = json.dumps(data, ensure_ascii=False, indent=2, sort_keys=True) + "\n"
        if check:
            if not path.exists() or path.read_text(encoding="utf-8") != content:
                raise SystemExit(f"Contract drift: run make contracts ({name})")
        else:
            path.write_text(content, encoding="utf-8", newline="\n")
    if typescript:
        check_typescript(spec)
    export_bridge(check)
    print(("API and event contracts are consistent" if check else "API and event contracts exported") + f" ({evidence})")


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--check", action="store_true")
    parser.add_argument("--check-typescript", action="store_true")
    args = parser.parse_args()
    export(args.check, args.check_typescript)

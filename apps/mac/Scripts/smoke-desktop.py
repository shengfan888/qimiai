#!/usr/bin/env python3
"""Disposable loopback WebKit/PTY smoke; synthetic credentials never enter Keychain."""
import base64
import hashlib
import http.server
import json
import os
import pathlib
import subprocess
import sys
import tempfile
import threading
import time

bundle = pathlib.Path(sys.argv[1]).resolve()
root = pathlib.Path(tempfile.mkdtemp(prefix='fde-desktop-smoke-'))
report = root / 'report.json'
class Fixture(http.server.BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass
    def do_GET(self):
        content = b'SYNTHETIC_AUTHENTICATED' if 'fde_smoke=authenticated' in self.headers.get('Cookie', '') else b'SYNTHETIC_WORKBENCH'
        content = b'<!doctype html><meta charset="utf-8"><body>' + content + b'</body>'
        self.send_response(200); self.send_header('Content-Type', 'text/html; charset=utf-8'); self.send_header('Content-Length', str(len(content))); self.end_headers(); self.wfile.write(content)
    def do_POST(self):
        length = int(self.headers.get('Content-Length', '0'))
        if length > 2048: self.send_error(413); return
        data = json.loads(self.rfile.read(length))
        expected = base64.urlsafe_b64encode(hashlib.sha256(data.get('verifier', '').encode()).digest()).decode().rstrip('=')
        valid = self.path == '/v1/auth/handoffs/exchange' and self.headers.get('Origin') == origin and self.headers.get('Idempotency-Key') and expected == data.get('code')
        self.send_response(200 if valid else 403)
        if valid: self.send_header('Set-Cookie', 'fde_smoke=authenticated; HttpOnly; SameSite=Strict; Path=/')
        self.send_header('Content-Length', '2'); self.end_headers(); self.wfile.write(b'{}')
server = http.server.ThreadingHTTPServer(('127.0.0.1', 0), Fixture)
origin = 'http://127.0.0.1:' + str(server.server_port)
threading.Thread(target=server.serve_forever, daemon=True).start()
# Launch the bundle's executable as an app process. No launch-service registration
# or installation is needed; it remains a disposable, unsigned development bundle.
config = root / 'desktop.json'
config.write_text(json.dumps({'webOrigin': origin, 'backendOrigin': origin, 'development': True,
    'mainBundleID': 'ai.fde.workbench.development', 'agentBundleID': 'ai.fde.workbench.development.agent',
    'credentialService': 'ai.fde.workbench.synthetic-unused', 'allowedObjectHosts': ['127.0.0.1'],
    'developmentStateDirectory': (root / 'local-state').as_uri()}))
environment = dict(os.environ, FDE_DESKTOP_CONFIG=str(config))
process = subprocess.Popen([str(bundle / 'Contents/MacOS/FDEWorkbench'), '--ui-smoke', str(report), '--fixture-origin', origin], env=environment, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
try:
    deadline = time.monotonic() + 60
    while time.monotonic() < deadline and not report.exists():
        if process.poll() is not None: raise RuntimeError('App exited before smoke report')
        time.sleep(0.2)
    if not report.exists(): raise RuntimeError('Timed out waiting for app smoke report')
    result = json.loads(report.read_text())
    print(json.dumps(result, ensure_ascii=False, indent=2))
    print('Synthetic report:', report)
    if not result.get('passed'): raise SystemExit(1)
finally:
    process.terminate()
    try: process.wait(timeout=5)
    except subprocess.TimeoutExpired: process.kill(); process.wait()
    server.shutdown(); server.server_close()

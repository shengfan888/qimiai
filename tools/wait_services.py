import argparse
import time

import httpx
from fde.core.config import settings
from fde.core.db import engine
from sqlalchemy import text

parser = argparse.ArgumentParser()
parser.add_argument("--identity", action="store_true")
args = parser.parse_args()
deadline = time.monotonic() + 60
while True:
    try:
        if args.identity:
            response = httpx.get(settings.oidc_issuer + "/.well-known/openid-configuration", timeout=2)
        else:
            with engine.connect() as connection:
                connection.execute(text("SELECT 1"))
            response = httpx.get(settings.s3_endpoint + "/minio/health/live", timeout=2)
        response.raise_for_status()
        print("Local services ready")
        break
    except Exception:
        if time.monotonic() >= deadline:
            raise SystemExit("Local services did not become ready within 60 seconds") from None
        time.sleep(1)

"""Create a synthetic second identity only in the isolated browser-test database.

The caller consumes stdout privately; do not print or archive the returned cookie.
The normal login smoke still uses real Keycloak OIDC.
"""
import json
from uuid import uuid4

from fde.core.config import settings
from fde.core.db import SessionLocal
from fde.identity.models import Principal
from fde.identity.service import create_session
from sqlalchemy.engine import make_url

if settings.environment != "development" or not (
    make_url(settings.database_url).database or ""
).startswith("fde_test_ui"):
    raise SystemExit("Only a dedicated fde_test_ui* development database is permitted")
with SessionLocal.begin() as db:
    row = Principal(issuer="https://browser-fixture.invalid", subject=str(uuid4()),
                    display_name="隔离检查身份 B", kind="internal", is_admin=False,
                    email="session-b@example.invalid", email_verified=True)
    db.add(row)
    db.flush()
    _, cookie, _ = create_session(db, row.id, "internal")
    result = {"principal_id": row.id, "cookie": cookie}
print(json.dumps(result))

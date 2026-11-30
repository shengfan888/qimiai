"""Grant the exact local UI test principal admin rights in the dedicated fixture DB."""
import argparse

from fde.core.config import settings
from fde.core.db import SessionLocal
from fde.identity.models import Principal
from sqlalchemy import select
from sqlalchemy.engine import make_url


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("principal_id")
    args = parser.parse_args()
    database = make_url(settings.database_url).database
    if not database or not database.startswith("fde_test_ui") or settings.environment != "development":
        raise SystemExit("UI seed only permits a dedicated fde_test_ui* development database")
    with SessionLocal.begin() as db:
        principal = db.scalar(select(Principal).where(Principal.id == args.principal_id).with_for_update())
        if not principal or principal.kind != "internal" or principal.issuer != "http://localhost:8080/realms/fde":
            raise SystemExit("The exact local realm internal principal must already have logged in")
        if not principal.is_admin:
            principal.is_admin = True
            principal.revision += 1
    print("Dedicated UI test principal prepared")


if __name__ == "__main__":
    main()

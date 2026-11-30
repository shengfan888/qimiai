import argparse

from cryptography.fernet import Fernet
from fde.core.config import settings
from fde.core.db import SessionLocal
from fde.identity.models import Principal
from sqlalchemy import select


def storage():
    from botocore.exceptions import ClientError
    from fde.assets.storage import get_store

    if settings.environment == "production":
        raise SystemExit("Production buckets must be provisioned through the approved infrastructure process")
    store = get_store()
    try:
        store.client.head_bucket(Bucket=store.bucket)
    except ClientError as exc:
        if exc.response["Error"]["Code"] not in {"404", "NoSuchBucket", "NotFound"}:
            raise
        store.client.create_bucket(Bucket=store.bucket)
    store.client.put_bucket_versioning(Bucket=store.bucket, VersioningConfiguration={"Status": "Enabled"})
    store.client.put_bucket_lifecycle_configuration(Bucket=store.bucket, LifecycleConfiguration={
        "Rules": [{"ID": "uncommitted-uploads", "Status": "Enabled", "Filter": {"Prefix": "uploads/"},
                   "AbortIncompleteMultipartUpload": {"DaysAfterInitiation": 1},
                   "Expiration": {"Days": 2}, "NoncurrentVersionExpiration": {"NoncurrentDays": 2}}]})
    print("Development bucket initialized with versioning and upload-only expiry")


def main():
    parser = argparse.ArgumentParser()
    commands = parser.add_subparsers(dest="command", required=True)
    commands.add_parser("storage")
    commands.add_parser("key")
    admin = commands.add_parser("admin")
    admin.add_argument("--issuer", required=True)
    admin.add_argument("--subject", required=True)
    args = parser.parse_args()
    if args.command == "storage":
        storage()
    elif args.command == "key":
        print(Fernet.generate_key().decode())
    else:
        with SessionLocal.begin() as db:
            principal = db.scalar(select(Principal).where(Principal.issuer == args.issuer,
                Principal.subject == args.subject, Principal.kind == "internal").with_for_update())
            if not principal:
                raise SystemExit("Exact internal OIDC principal must already have logged in")
            principal.is_admin = True
            principal.revision += 1
        print("Exact principal granted administrator role; no email identity merging")


if __name__ == "__main__":
    main()

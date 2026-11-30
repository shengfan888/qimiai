"""Local Compose backup and isolated restore. Never targets a production database."""
import argparse
import hashlib
import json
import re
import subprocess
from datetime import UTC, datetime
from pathlib import Path

import psycopg
from botocore.exceptions import ClientError
from fde.assets.storage import get_store
from fde.core.config import settings
from psycopg import sql
from sqlalchemy.engine import make_url

ROOT = Path(__file__).resolve().parents[1]
COMPOSE = ["docker", "compose", "-f", str(ROOT / "infra/compose.yaml"), "exec", "-T", "db"]


def sha(path):
    digest = hashlib.sha256()
    with path.open("rb") as file:
        for chunk in iter(lambda: file.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def check_local():
    url = make_url(settings.database_url)
    if settings.environment == "production" or url.host not in {"localhost", "127.0.0.1", "db"}:
        raise SystemExit("This utility only manages the isolated development Compose environment")
    return url


def create(destination):
    url = check_local()
    destination.mkdir(parents=True, exist_ok=False)
    (destination / "objects").mkdir()
    dump = destination / "database.dump"
    with psycopg.connect(url.set(drivername="postgresql").render_as_string(hide_password=False)) as connection:
        connection.execute("SET TRANSACTION ISOLATION LEVEL REPEATABLE READ READ ONLY")
        snapshot = connection.execute("SELECT pg_export_snapshot()").fetchone()[0]
        facts = {
            "principals": connection.execute("SELECT count(*) FROM identity.principals").fetchone()[0],
            "memberships": connection.execute("SELECT count(*) FROM access.memberships").fetchone()[0],
            "releases": connection.execute("SELECT id,manifest_sha256 FROM delivery.releases ORDER BY id").fetchall(),
            "files": connection.execute("SELECT v.storage_key,v.sha256,v.size FROM assets.versions v JOIN assets.assets a ON a.id=v.asset_id WHERE v.deleted_at IS NULL AND a.status='active'").fetchall(),
        }
        with dump.open("wb") as file:
            subprocess.run(COMPOSE + ["pg_dump", "-U", url.username, "-d", url.database,
                "--format=custom", "--no-owner", "--snapshot", snapshot], stdout=file, check=True)
        store = get_store()
        versions = []
        for page in store.client.get_paginator("list_object_versions").paginate(Bucket=store.bucket):
            for item in page.get("Versions", []):
                response = store.client.get_object(Bucket=store.bucket, Key=item["Key"], VersionId=item["VersionId"])
                digest = hashlib.sha256()
                temporary = destination / "objects" / "incoming"
                with temporary.open("wb") as file:
                    for chunk in response["Body"].iter_chunks(1024 * 1024):
                        file.write(chunk)
                        digest.update(chunk)
                response["Body"].close()
                content_hash = digest.hexdigest()
                temporary.replace(destination / "objects" / content_hash)
                versions.append({"key": item["Key"], "version": item["VersionId"],
                    "sha256": content_hash, "size": item["Size"], "deleted": False,
                    "last_modified": item["LastModified"].isoformat()})
            for item in page.get("DeleteMarkers", []):
                versions.append({"key": item["Key"], "deleted": True,
                                 "last_modified": item["LastModified"].isoformat()})
    manifest = {"format": 1, "created_at": datetime.now(UTC).isoformat(),
                "database_sha256": sha(dump), "database": url.database,
                "bucket": store.bucket, "objects": versions, "facts": facts}
    (destination / "manifest.json").write_text(json.dumps(manifest, ensure_ascii=False, indent=2))
    print(f"Backup verified: database and {len(versions)} object versions/markers")


def restore(source, target):
    url = check_local()
    if not re.fullmatch(r"fde_restore_[a-z0-9_]{1,40}", target):
        raise SystemExit("Restore database must be a new fde_restore_* name")
    manifest = json.loads((source / "manifest.json").read_text())
    if manifest["format"] != 1 or sha(source / "database.dump") != manifest["database_sha256"]:
        raise SystemExit("Backup database checksum mismatch")
    for item in manifest["objects"]:
        if not item["deleted"] and (not re.fullmatch(r"[0-9a-f]{64}", item["sha256"])
                or sha(source / "objects" / item["sha256"]) != item["sha256"]):
            raise SystemExit("Backup object checksum mismatch")
    maintenance = url.set(drivername="postgresql", database="postgres").render_as_string(hide_password=False)
    with psycopg.connect(maintenance, autocommit=True) as conn:
        if conn.execute("SELECT 1 FROM pg_database WHERE datname=%s", (target,)).fetchone():
            raise SystemExit("Target already exists; never overwrite a restore or user database")
        conn.execute(sql.SQL("CREATE DATABASE {}").format(sql.Identifier(target)))
    with (source / "database.dump").open("rb") as file:
        subprocess.run(COMPOSE + ["pg_restore", "-U", url.username, "-d", target,
                                  "--no-owner", "--exit-on-error"], stdin=file, check=True)
    restore_url = url.set(drivername="postgresql", database=target).render_as_string(hide_password=False)
    with psycopg.connect(restore_url) as conn:
        conn.execute("UPDATE processing.runtime_state SET generation=generation+1,recovery_mode=true")
        conn.execute("UPDATE processing.jobs SET state='cancelled',lease_token=NULL WHERE state IN ('queued','leased')")
        conn.execute("UPDATE execution.runs SET state='unknown' WHERE state != 'ended'")
        projects = conn.execute("SELECT count(*) FROM projects.projects").fetchone()[0]
        releases = conn.execute("SELECT count(*) FROM delivery.releases").fetchone()[0]
        if manifest.get("facts"):
            actual = conn.execute("SELECT id,manifest_sha256 FROM delivery.releases ORDER BY id").fetchall()
            if [list(row) for row in actual] != manifest["facts"]["releases"]:
                raise SystemExit("Restored fixed release manifests differ")
            for name, query in (("principals", "SELECT count(*) FROM identity.principals"),
                                ("memberships", "SELECT count(*) FROM access.memberships")):
                if conn.execute(query).fetchone()[0] != manifest["facts"][name]:
                    raise SystemExit("Restored identity/authorization counts differ")
    store = get_store()
    bucket = target.replace("_", "-")
    try:
        store.client.head_bucket(Bucket=bucket)
    except ClientError as exc:
        if exc.response["Error"]["Code"] not in {"404", "NoSuchBucket", "NotFound"}:
            raise
        store.client.create_bucket(Bucket=bucket)
    else:
        raise SystemExit("Restore bucket already exists; refusing to overwrite it")
    store.client.put_bucket_versioning(Bucket=bucket, VersioningConfiguration={"Status": "Enabled"})
    for item in sorted(manifest["objects"], key=lambda obj: obj["last_modified"]):
        if item["deleted"]:
            store.client.delete_object(Bucket=bucket, Key=item["key"])
        else:
            store.client.upload_file(str(source / "objects" / item["sha256"]), bucket, item["key"])
    for key, expected_hash, expected_size in manifest.get("facts", {}).get("files", []):
        content = store.client.get_object(Bucket=bucket, Key=key)["Body"]
        digest, size = hashlib.sha256(), 0
        for chunk in content.iter_chunks(1024 * 1024):
            digest.update(chunk)
            size += len(chunk)
        content.close()
        if size != expected_size or digest.hexdigest() != expected_hash:
            raise SystemExit("Restored referenced payload does not match the immutable version")
    print(f"Isolated restore verified: {projects} projects, {releases} releases; recovery mode ON, old jobs cancelled")
    print(f"Database: {target}; bucket: {bucket}. External calls remain disabled.")


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    commands = parser.add_subparsers(dest="command", required=True)
    backup = commands.add_parser("create")
    backup.add_argument("directory", type=Path)
    recovery = commands.add_parser("restore")
    recovery.add_argument("directory", type=Path)
    recovery.add_argument("--target", required=True)
    args = parser.parse_args()
    if args.command == "create":
        create(args.directory)
    else:
        restore(args.directory, args.target)

"""S3 multipart transport. Production never falls back to a local directory."""

import hashlib

import boto3
from botocore.config import Config
from botocore.exceptions import ClientError

from fde.core.config import settings


class S3Store:
    def __init__(self):
        options = dict(
            aws_access_key_id=settings.s3_access_key,
            aws_secret_access_key=settings.s3_secret_key,
            region_name=settings.s3_region,
            config=Config(signature_version="s3v4", s3={"addressing_style": "path"}),
        )
        self.bucket = settings.s3_bucket
        self.client = boto3.client("s3", endpoint_url=settings.s3_endpoint, **options)
        self.signer = boto3.client(
            "s3", endpoint_url=settings.s3_public_endpoint or settings.s3_endpoint, **options
        )

    def initiate(self, key: str, media_type: str) -> str:
        return self.client.create_multipart_upload(
            Bucket=self.bucket, Key=key, ContentType=media_type
        )["UploadId"]

    def sign_part(self, key: str, upload_id: str, number: int, size: int) -> str:
        return self.signer.generate_presigned_url(
            "upload_part",
            Params=dict(Bucket=self.bucket, Key=key, UploadId=upload_id, PartNumber=number, ContentLength=size),
            ExpiresIn=300,
            HttpMethod="PUT",
        )

    def complete(self, key: str, upload_id: str, parts: list[dict]):
        try:
            self.client.complete_multipart_upload(
                Bucket=self.bucket, Key=key, UploadId=upload_id,
                MultipartUpload={"Parts": parts},
            )
        except ClientError as exc:
            # A lost completion response is reconciled against the deterministic session key.
            if exc.response["Error"]["Code"] != "NoSuchUpload":
                raise
            self.client.head_object(Bucket=self.bucket, Key=key)

    def chunks(self, key: str, *, byte_range: tuple[int, int] | None = None):
        options = {"Range": f"bytes={byte_range[0]}-{byte_range[1]}"} if byte_range else {}
        body = self.client.get_object(Bucket=self.bucket, Key=key, **options)["Body"]
        try:
            yield from body.iter_chunks(chunk_size=1024 * 1024)
        finally:
            body.close()

    def copy(self, source: str, destination: str):
        # Managed transfer handles objects larger than the single-copy S3 limit.
        self.client.copy({"Bucket": self.bucket, "Key": source}, self.bucket, destination)

    def matches(self, key, sha256, size):
        try:
            head = self.client.head_object(Bucket=self.bucket, Key=key)
        except ClientError as exc:
            if exc.response["Error"]["Code"] in {"404", "NoSuchKey", "NotFound"}:
                return False
            raise
        if head["ContentLength"] != size:
            return False
        digest = hashlib.sha256()
        for chunk in self.chunks(key):
            digest.update(chunk)
        return digest.hexdigest() == sha256

    def purge(self, key, *, guard):
        """Purge exactly one content key, including all versions and delete markers."""
        objects = []
        deleted = 0
        for page in self.client.get_paginator("list_object_versions").paginate(Bucket=self.bucket, Prefix=key):
            objects.extend({"Key": key, "VersionId": item["VersionId"]}
                           for item in page.get("Versions", []) + page.get("DeleteMarkers", [])
                           if item["Key"] == key)
        for offset in range(0, len(objects), 1000):
            with guard():
                response = self.client.delete_objects(Bucket=self.bucket,
                    Delete={"Objects": objects[offset:offset + 1000], "Quiet": True})
            if response.get("Errors"):
                raise RuntimeError("object_version_purge_incomplete")
            deleted += len(objects[offset:offset + 1000])
        return deleted

    def delete(self, key: str):
        self.client.delete_object(Bucket=self.bucket, Key=key)

    def abort(self, key: str, upload_id: str):
        try:
            self.client.abort_multipart_upload(Bucket=self.bucket, Key=key, UploadId=upload_id)
        except ClientError as exc:
            if exc.response["Error"]["Code"] != "NoSuchUpload":
                raise


def get_store() -> S3Store:
    return S3Store()

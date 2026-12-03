from functools import lru_cache
from pathlib import Path
from typing import Literal

from pydantic import Field, model_validator
from pydantic_settings import BaseSettings, SettingsConfigDict


class Settings(BaseSettings):
    model_config = SettingsConfigDict(env_prefix="FDE_", env_file=".env", extra="ignore")
    environment: str = "development"
    database_url: str = "postgresql+psycopg://fde:fde-local@127.0.0.1:55432/fde"
    internal_origin: str = "http://localhost:5173"
    portal_origin: str = "http://localhost:5174"
    api_origin: str = "http://localhost:8000"
    portal_api_origin: str = "http://localhost:8001"
    cookie_secure: bool = True
    session_hours: int = 12
    oidc_issuer: str = "http://localhost:8080/realms/fde"
    oidc_client_id: str = "fde-workbench"
    oidc_client_secret: str = ""
    oidc_backchannel_issuer: str = ""
    oidc_internal_group: str = "fde-internal"
    oidc_require_mfa: bool = True
    allow_dev_auth: bool = False
    deployment_generation: int = 1
    recovery_mode: bool = False
    s3_endpoint: str = "http://127.0.0.1:59000"
    s3_public_endpoint: str = "http://127.0.0.1:59000"
    s3_bucket: str = "fde-local"
    s3_access_key: str = "fde-local"
    s3_secret_key: str = "fde-local-storage-secret"
    s3_region: str = "us-east-1"
    local_storage_root: Path = Path(".local/storage")
    parser_mode: str = "docker"
    parser_image: str = "fde-parser:local"
    parser_timeout_seconds: int = 60
    parser_max_bytes: int = 52_428_800
    parser_max_output_chars: int = 1_000_000
    ocr_local_provider: Literal["none", "rapidocr", "paddleocr", "paddleocr_http"] = "none"
    ocr_paddle_endpoint: str = ""
    ocr_timeout_seconds: int = Field(default=30, ge=5, le=180)
    event_retention_days: int = 30
    email_digest_enabled: bool = False
    smtp_host: str = ""
    smtp_port: int = Field(default=465, ge=1, le=65535)
    smtp_security: Literal["ssl", "starttls"] = "ssl"
    smtp_username: str = ""
    smtp_password: str = ""
    smtp_from_address: str = ""
    smtp_timeout_seconds: int = Field(default=20, ge=1, le=60)
    git_webhook_secret: str = ""
    model_providers_json: str = "{}"
    max_request_bytes: int = 2_097_152
    response_encryption_key: str = "iDd2Qt-0CQ2LItqox-1WPEh5TvW8y8BfGgDXt5pfJUg="

    @model_validator(mode="after")
    def production_constraints(self):
        if self.environment not in {"development", "test", "production"}:
            raise ValueError("Unknown environment")
        if self.environment == "production":
            origins = [self.internal_origin, self.portal_origin, self.api_origin,
                       self.portal_api_origin, self.oidc_issuer]
            if not all(origin.startswith("https://") for origin in origins):
                raise ValueError("Production origins and issuer require HTTPS")
            if (self.allow_dev_auth or not self.cookie_secure or self.parser_mode != "docker"
                    or not self.oidc_client_secret or not self.oidc_require_mfa):
                raise ValueError("Unsafe production authentication/parser configuration")
            if self.internal_origin == self.portal_origin or self.api_origin == self.portal_api_origin:
                raise ValueError("Portal and internal origins must be separate")
            if self.s3_secret_key == "fde-local-storage-secret":
                raise ValueError("Production must use configured storage credentials")
            if self.response_encryption_key == "iDd2Qt-0CQ2LItqox-1WPEh5TvW8y8BfGgDXt5pfJUg=":
                raise ValueError("Production requires a private response encryption key")
            if self.oidc_backchannel_issuer and not self.oidc_backchannel_issuer.startswith("https://"):
                raise ValueError("Production OIDC backchannel requires HTTPS")
        return self


@lru_cache
def get_settings() -> Settings:
    return Settings()


settings = get_settings()

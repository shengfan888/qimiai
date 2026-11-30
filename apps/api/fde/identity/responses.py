"""Identity responses contain only fields already selected by the identity API."""
from datetime import datetime
from typing import Literal

from fde.core.responses import Output, PrincipalSummary, Role


class CurrentPrincipalOutput(PrincipalSummary):
    is_admin: bool


class AdminStatusOutput(Output):
    is_admin: bool
    unlocked: bool
    expires_at: datetime | None


class AdminLockOutput(Output):
    locked: Literal[True]


class CsrfOutput(Output):
    csrf_token: str


class LogoutOutput(Output):
    logged_out: Literal[True]


class DeviceOutput(Output):
    id: str
    name: str
    revision: int
    expires_at: datetime
    revoked: bool


class DeviceRegistrationOutput(Output):
    id: str
    name: str
    revision: int
    expires_at: datetime
    token: str


class NativeLoginExchangeOutput(Output):
    account_id: str
    device_id: str
    token: str
    expires_at: datetime


class DeviceRevocationOutput(Output):
    id: str
    revision: int
    revoked: Literal[True]


class DeviceTelemetryReceiptOutput(Output):
    id: str
    device_id: str
    revision: int
    received_at: datetime


class DeviceTelemetryCursorOutput(Output):
    device_id: str
    revision: int
    received_at: datetime | None


class InvitationOutput(Output):
    id: str
    code: str
    expires_at: datetime
    delivery: Literal['manual']
    note: str


class InvitationAcceptedOutput(Output):
    project_id: str
    role: Role


class HandoffOutput(Output):
    code: str
    expires_at: datetime

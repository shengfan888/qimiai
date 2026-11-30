"""Public response DTOs; fields mirror the domain's authorized wire projection."""
from datetime import datetime
from typing import Literal

from fde.core.responses import (
    Output,
    PrincipalSummary,
    Role,
)


class CustomerOrgOutput(Output):
    id: str
    revision: int
    name: str


class ProjectOutput(Output):
    id: str
    revision: int
    customer_org_id: str
    name: str
    description: str
    owner_id: str
    status: str
    created_at: datetime
    updated_at: datetime


class MilestoneOutput(Output):
    id: str
    revision: int
    project_id: str
    title: str
    description: str
    status: str
    due_at: datetime | None


class MembershipOutput(Output):
    id: str
    project_id: str
    principal_id: str
    role: Role
    active: bool
    revision: int

class ProjectMemberOutput(MembershipOutput):
    principal: PrincipalSummary

class MembershipChangeOutput(MembershipOutput):
    project_revision: int

class CustomerContactChangeOutput(Output):
    id: str
    revision: int
    display_name: str
    active: bool
    project_revision: int


class ProjectDetailOutput(ProjectOutput):
    my_role: Literal['owner', 'editor', 'viewer'] | None


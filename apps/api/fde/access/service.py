from sqlalchemy import select

from fde.access.models import Membership, PolicyRevision
from fde.core.errors import Problem

INTERNAL_ROLES = {"owner", "editor", "viewer"}
CUSTOMER_ROLES = {"customer_submitter", "customer_confirmer"}
ACTION_ROLES = {
    "project.read": INTERNAL_ROLES,
    "project.edit": {"owner", "editor"},
    "project.manage": {"owner"},
    "project.publish": {"owner"},
    "execution.start": {"owner", "editor"},
    "portal.read": CUSTOMER_ROLES,
    "portal.submit": CUSTOMER_ROLES,
    "portal.confirm": {"customer_confirmer"},
}


def revision(db, project_id: str) -> int:
    row = db.get(PolicyRevision, project_id)
    return row.revision if row else 0


def authorize(db, actor, action, project_id=None, *, audience="internal", owner_id=None,
              participants=None):
    from fde.identity.service import get_actor

    current = get_actor(db, actor.id)
    guard = {"actor_id": actor.id, "action": action, "project_id": project_id,
             "audience": audience, "owner_id": owner_id, "participants": participants}
    guards = db.info.setdefault("guards", [])
    if guard not in guards:
        guards.append(guard)
    if participants and actor.id not in participants and actor.id != owner_id:
        raise Problem(403, "audience_denied", "当前成员不在明确指定的受众中")
    if audience == "private" or action.startswith("private."):
        if actor.id != owner_id and actor.id not in (participants or []):
            raise Problem(403, "private_resource", "只有该资料的参与者可以访问")
        if action.startswith("private.") and project_id is None:
            return
    if action in {"admin.manage", "project.create"}:
        if current.kind == "internal" and current.is_admin:
            return
        raise Problem(403, "admin_required", "需要管理员权限")
    if action in {"private.read", "private.edit"}:
        action = "portal.read" if actor.kind == "customer" else "project.read"
    if action not in ACTION_ROLES or not project_id:
        raise Problem(403, "action_denied", "未授权的操作")
    query = select(PolicyRevision).where(PolicyRevision.project_id == project_id)
    if db.info.get("write"):
        query = query.with_for_update()
    policy = db.scalar(query.execution_options(populate_existing=True))
    if not policy:
        raise Problem(404, "project_not_found", "项目不存在或不可访问")
    if action.startswith("portal."):
        if current.kind != "customer":
            raise Problem(403, "customer_role_required", "客户操作必须由客户身份完成")
    elif current.kind != "internal":
        raise Problem(403, "internal_only", "该操作仅对内部成员开放")
    if current.is_admin and current.kind == "internal" and not action.startswith("portal."):
        return
    membership = db.scalar(select(Membership).where(
        Membership.project_id == project_id, Membership.principal_id == actor.id,
        Membership.active.is_(True)).execution_options(populate_existing=True))
    if not membership or membership.role not in ACTION_ROLES[action]:
        raise Problem(403, "forbidden", "无权访问此项目或执行此操作")
    if current.kind == "customer" and audience == "internal" and not action.startswith("portal."):
        raise Problem(403, "audience_denied", "资料未对客户发布")


def filter_projects(db, actor, action="project.read") -> list[str]:
    from fde.identity.service import get_actor

    current = get_actor(db, actor.id)
    if action not in ACTION_ROLES:
        return []
    if action.startswith("portal.") != (current.kind == "customer"):
        return []
    if current.is_admin and current.kind == "internal":
        return list(db.scalars(select(PolicyRevision.project_id)))
    return list(db.scalars(select(Membership.project_id).where(
        Membership.principal_id == actor.id, Membership.active.is_(True),
        Membership.role.in_(ACTION_ROLES[action]))))


def create_project_access(db, actor, project_id):
    authorize(db, actor, "project.create")
    db.add(PolicyRevision(project_id=project_id, revision=1))
    db.add(Membership(project_id=project_id, principal_id=actor.id, role="owner", active=True))
    db.flush()


def set_membership(db, actor, project_id, principal_id, role, active=True):
    from fde.audit.service import record
    from fde.identity.service import get_actor
    from fde.notifications.service import emit

    authorize(db, actor, "project.manage", project_id)
    member = get_actor(db, principal_id)
    allowed = INTERNAL_ROLES if member.kind == "internal" else CUSTOMER_ROLES
    if role not in allowed:
        raise Problem(422, "invalid_role", "角色与成员身份不相符")
    existing = db.scalar(select(Membership).where(Membership.project_id == project_id,
                         Membership.principal_id == principal_id).with_for_update())
    if existing and existing.role == "owner" and (not active or role != "owner"):
        others = db.scalar(select(Membership.id).where(Membership.project_id == project_id,
                           Membership.role == "owner", Membership.active.is_(True),
                           Membership.principal_id != principal_id).limit(1))
        if not others:
            raise Problem(409, "last_owner", "项目必须保留至少一名负责人")
    if existing:
        existing.role, existing.active = role, active
        existing.revision += 1
    else:
        existing = Membership(project_id=project_id, principal_id=principal_id,
                              role=role, active=active)
        db.add(existing)
    policy = db.get(PolicyRevision, project_id)
    policy.revision += 1
    db.flush()
    emit(db, actor, "policy.revised", project_id, project_id, policy.revision)
    record(db, actor, "membership.changed", project_id, principal_id,
           {"role": role, "active": active, "policy_revision": policy.revision})
    return _membership(existing)


def _membership(row):
    return {key: getattr(row, key) for key in
            ("id", "project_id", "principal_id", "role", "active", "revision")}


def list_memberships(db, actor, project_id):
    authorize(db, actor, "project.read", project_id)
    return [_membership(row) for row in db.scalars(select(Membership).where(
        Membership.project_id == project_id).order_by(Membership.id))]


def member_options(db, actor, project_id, *, purpose="conversation", kind=None, q=None,
                   after=None, limit=50):
    from fde.identity.service import principal_options

    actions = {"conversation": "project.read", "assignee": "project.edit", "membership": "project.manage"}
    if purpose not in actions:
        raise Problem(422, "member_option_purpose", "未知的成员选择用途")
    authorize(db, actor, actions[purpose], project_id)
    query = select(Membership).where(Membership.project_id == project_id)
    if purpose != "membership":
        query = query.where(Membership.active.is_(True))
    if purpose == "assignee":
        query = query.where(Membership.role.in_({"owner", "editor"}))
    members = {row.principal_id: row for row in db.scalars(query)}
    page = principal_options(db, allowed_ids=list(members), include_internal=purpose == "membership",
                             kind=kind, q=q, after=after, limit=limit)
    for item in page["items"]:
        member = members.get(item["id"])
        item.update(role=member.role if member else None,
                    membership_id=member.id if member else None,
                    active=bool(member and member.active))
    return page


def current_role(db, actor, project_id):
    """Only the caller's current role; administrator authority is a separate identity fact."""
    authorize(db, actor, "portal.read" if actor.kind == "customer" else "project.read", project_id)
    return db.scalar(select(Membership.role).where(Membership.project_id == project_id,
        Membership.principal_id == actor.id, Membership.active.is_(True)))


def bump_revision(db, project_id):
    policy = db.scalar(select(PolicyRevision).where(
        PolicyRevision.project_id == project_id).with_for_update())
    if not policy:
        raise Problem(404, "project_not_found", "项目不存在")
    policy.revision += 1
    db.flush()
    return policy.revision


def accept_invitation_membership(db, actor, project_id, role):
    """Only identity's verified, locked, unconsumed invitation may call this service."""
    from fde.notifications.service import emit

    if actor.kind != "customer" or role not in CUSTOMER_ROLES:
        raise Problem(403, "invitation_role_invalid", "客户身份不符")
    bump_revision(db, project_id)
    row = db.scalar(select(Membership).where(Membership.project_id == project_id,
                                             Membership.principal_id == actor.id).with_for_update())
    if row:
        row.active, row.role = True, role
        row.revision += 1
    else:
        db.add(Membership(project_id=project_id, principal_id=actor.id, role=role))
    db.flush()
    emit(db, actor, "policy.revised", project_id, project_id, revision(db, project_id))


def notification_recipients(db, project_id, *, roles=None, principal_ids=None):
    """Current member value objects for the internal notification dispatcher.

    Membership is required even for administrators: project association never subscribes
    unrelated administrators to customer work or private conversations.
    """
    from fde.identity.service import get_actor

    requested_roles = set(roles) if roles is not None else INTERNAL_ROLES | CUSTOMER_ROLES
    if not requested_roles <= INTERNAL_ROLES | CUSTOMER_ROLES:
        raise ValueError("Unsupported notification recipient role")
    query = select(Membership).where(
        Membership.project_id == project_id,
        Membership.active.is_(True),
        Membership.role.in_(requested_roles),
    )
    if principal_ids is not None:
        query = query.where(Membership.principal_id.in_(principal_ids))
    result = []
    for membership in db.scalars(query.order_by(Membership.principal_id)):
        try:
            principal = get_actor(db, membership.principal_id)
        except Problem:
            continue
        valid_roles = CUSTOMER_ROLES if principal.kind == "customer" else INTERNAL_ROLES
        if membership.role in valid_roles:
            result.append({"id": principal.id, "kind": principal.kind, "role": membership.role})
    return result

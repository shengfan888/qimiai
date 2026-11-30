import hashlib
import json

from sqlalchemy import select

from fde.access import service as access
from fde.conversations.models import (
    Conversation,
    Member,
    Message,
    MessageRevision,
    PortalConversation,
    PortalMember,
    PortalMessage,
)
from fde.core.api import serialize
from fde.core.db import utcnow
from fde.core.errors import Problem
from fde.identity import service as identity

CONVERSATION_FIELDS = [
    "id",
    "revision",
    "project_id",
    "kind",
    "title",
    "history_mode",
    "created_at",
]
MESSAGE_FIELDS = [
    "id",
    "revision",
    "project_id",
    "conversation_id",
    "author_id",
    "body",
    "references",
    "edited_at",
    "deleted_at",
    "created_at",
]
MEMBER_FIELDS = [
    "id",
    "revision",
    "principal_id",
    "active",
    "joined_at",
    "history_since",
    "last_read_id",
]
CUSTOMER_KINDS = {"customer_group", "customer_private"}
PRIVATE_KINDS = {"private", "customer_private"}


def _members(db, conversation_id):
    return db.scalars(
        select(Member).where(Member.conversation_id == conversation_id, Member.active.is_(True))
    ).all()


def _internal_access(ctx, conversation_id, *, write=False, lock=False):
    row = ctx.get(Conversation, conversation_id, lock=lock)
    ctx.require("project.read", row.project_id)
    members = _members(ctx.db, row.id)
    ids = [member.principal_id for member in members]
    ctx.require(
        "private.edit" if write else "private.read",
        row.project_id,
        audience="private",
        participants=ids,
    )
    own = next((member for member in members if member.principal_id == ctx.actor.id), None)
    if own is None:
        raise Problem(404, "conversation_not_found", "Conversation not found")
    return row, own, members


def _portal_access(ctx, conversation_id, *, write=False, lock=False):
    query = select(PortalConversation).where(PortalConversation.id == conversation_id)
    if lock:
        query = query.with_for_update()
    row = ctx.db.scalar(query)
    if row is None:
        raise Problem(404, "conversation_not_found", "Published conversation not found")
    ctx.require("portal.submit" if write else "portal.read", row.project_id)
    members = ctx.db.scalars(
        select(PortalMember).where(
            PortalMember.conversation_id == row.id, PortalMember.active.is_(True)
        )
    ).all()
    own = next((member for member in members if member.principal_id == ctx.actor.id), None)
    if own is None:
        raise Problem(404, "conversation_not_found", "Conversation not found")
    ctx.require(
        "private.edit" if write else "private.read",
        row.project_id,
        audience="private",
        participants=[member.principal_id for member in members],
    )
    return row, own, members


def _changed(ctx, conversation, row, event, *, recipient_ids=None):
    ctx.db.flush()
    ids = (
        recipient_ids
        if recipient_ids is not None
        else [member.principal_id for member in _members(ctx.db, conversation.id)]
    )
    ctx.audit(event, conversation.project_id, row.id)
    # Deliberately no message text, title, attachment metadata or snippets in events.
    ctx.emit(
        event, conversation.project_id, row.id, row.revision, audience="private", participants=ids
    )


def _eligible_member(db, project_id, principal_id, kind):
    actor = identity.get_actor(db, principal_id)
    customer = actor.kind == "customer"
    if customer and kind not in CUSTOMER_KINDS:
        raise Problem(
            422,
            "internal_conversation_only",
            "Customers cannot be added to an internal conversation",
        )
    access.authorize(db, actor, "portal.read" if customer else "project.read", project_id)
    return actor


def _project_member(ctx, conversation, member):
    if conversation.kind not in CUSTOMER_KINDS:
        return
    row = ctx.db.get(PortalMember, member.id)
    fields = [
        "project_id",
        "conversation_id",
        "principal_id",
        "active",
        "history_since",
        "joined_at",
        "last_read_id",
        "revision",
    ]
    values = {key: getattr(member, key) for key in fields}
    if row is None:
        ctx.db.add(PortalMember(id=member.id, **values))
    else:
        for key, value in values.items():
            setattr(row, key, value)


def _create(ctx, project_id, kind, title, principal_ids, history_mode):
    ids = list(dict.fromkeys([ctx.actor.id, *principal_ids]))
    if kind in PRIVATE_KINDS and len(ids) != 2:
        raise Problem(
            422, "private_participant_count", "Private conversations need exactly two participants"
        )
    actors = [_eligible_member(ctx.db, project_id, principal_id, kind) for principal_id in ids]
    if kind == "customer_private" and sum(actor.kind == "customer" for actor in actors) != 1:
        raise Problem(
            422,
            "customer_private_members",
            "A customer private conversation needs one customer and one internal contact",
        )
    conversation = Conversation(
        project_id=project_id,
        kind=kind,
        title=title,
        created_by=ctx.actor.id,
        history_mode=history_mode,
    )
    ctx.db.add(conversation)
    ctx.db.flush()
    if kind in CUSTOMER_KINDS:
        ctx.db.add(
            PortalConversation(
                id=conversation.id,
                project_id=project_id,
                kind=kind,
                title=title,
                history_mode=history_mode,
            )
        )
    for principal_id in ids:
        member = Member(
            project_id=project_id,
            conversation_id=conversation.id,
            principal_id=principal_id,
            joined_at=utcnow(),
            history_since=conversation.created_at,
        )
        ctx.db.add(member)
        ctx.db.flush()
        _project_member(ctx, conversation, member)
    access.bump_revision(ctx.db, project_id)
    _changed(ctx, conversation, conversation, "conversation.created")
    return serialize(conversation, CONVERSATION_FIELDS)


def create_conversation(ctx, project_id, data):
    from fde.projects.service import get_project

    ctx.require("project.read", project_id)
    get_project(ctx.db, project_id)
    if data.kind in CUSTOMER_KINDS:
        ctx.require("project.manage", project_id)
    return _create(ctx, project_id, data.kind, data.title, data.principal_ids, data.history_mode)


def create_customer_private(ctx, project_id, contact_id):
    from fde.delivery.service import allowed_contact

    ctx.require("portal.submit", project_id)
    contact = allowed_contact(ctx.db, ctx.actor, project_id, contact_id)
    return _create(
        ctx,
        project_id,
        "customer_private",
        contact["display_name"],
        [contact["principal_id"]],
        "since_join",
    )


def get_conversation(ctx, conversation_id):
    conversation, own, members = _internal_access(ctx, conversation_id)
    return {
        **serialize(conversation, CONVERSATION_FIELDS),
        "membership": serialize(own, MEMBER_FIELDS),
        "members": [
            {"principal_id": member.principal_id, "joined_at": member.joined_at.isoformat()}
            for member in members
        ],
    }


def portal_conversation(ctx, conversation_id):
    conversation, own, members = _portal_access(ctx, conversation_id)
    return {
        **serialize(conversation, CONVERSATION_FIELDS),
        "membership": serialize(own, MEMBER_FIELDS),
        "members": [
            {"principal_id": member.principal_id, "joined_at": member.joined_at.isoformat()}
            for member in members
        ],
    }


def list_conversations(ctx, project_id, after, limit):
    ctx.require("project.read", project_id)
    query = (
        select(Conversation)
        .join(Member, Member.conversation_id == Conversation.id)
        .where(
            Conversation.project_id == project_id,
            Member.principal_id == ctx.actor.id,
            Member.active.is_(True),
        )
        .order_by(Conversation.id)
        .limit(limit + 1)
    )
    if after:
        query = query.where(Conversation.id > after)
    rows = ctx.db.scalars(query).all()
    return {
        "items": [serialize(row, CONVERSATION_FIELDS) for row in rows[:limit]],
        "next_cursor": rows[limit - 1].id if len(rows) > limit else None,
    }


def portal_conversations(ctx, project_id, after, limit):
    ctx.require("portal.read", project_id)
    query = (
        select(PortalConversation)
        .join(PortalMember, PortalMember.conversation_id == PortalConversation.id)
        .where(
            PortalConversation.project_id == project_id,
            PortalMember.principal_id == ctx.actor.id,
            PortalMember.active.is_(True),
        )
        .order_by(PortalConversation.id)
        .limit(limit + 1)
    )
    if after:
        query = query.where(PortalConversation.id > after)
    rows = ctx.db.scalars(query).all()
    return {
        "items": [serialize(row, CONVERSATION_FIELDS) for row in rows[:limit]],
        "next_cursor": rows[limit - 1].id if len(rows) > limit else None,
    }


def set_member(ctx, conversation_id, principal_id, active):
    conversation, _, _ = _internal_access(ctx, conversation_id, write=True, lock=True)
    ctx.version(conversation)
    if conversation.kind in PRIVATE_KINDS:
        if active or principal_id != ctx.actor.id:
            raise Problem(
                409,
                "private_members_fixed",
                "Private membership is fixed; participants can only leave",
            )
    elif principal_id != ctx.actor.id or active:
        ctx.require("project.manage", conversation.project_id)
    if active:
        _eligible_member(ctx.db, conversation.project_id, principal_id, conversation.kind)
    row = ctx.db.scalar(
        select(Member)
        .where(Member.conversation_id == conversation.id, Member.principal_id == principal_id)
        .with_for_update()
    )
    if row is None:
        if not active:
            raise Problem(404, "member_not_found", "Conversation member not found")
        now = utcnow()
        row = Member(
            project_id=conversation.project_id,
            conversation_id=conversation.id,
            principal_id=principal_id,
            joined_at=now,
            history_since=conversation.created_at if conversation.history_mode == "all" else now,
        )
        ctx.db.add(row)
    else:
        if row.active != active:
            row.active = active
            if active:
                row.joined_at = utcnow()
                row.history_since = (
                    conversation.created_at if conversation.history_mode == "all" else row.joined_at
                )
                row.last_read_id = None
            row.revision += 1
    conversation.revision += 1
    ctx.db.flush()
    _project_member(ctx, conversation, row)
    projection = ctx.db.get(PortalConversation, conversation.id)
    if projection:
        projection.revision = conversation.revision
    access.bump_revision(ctx.db, conversation.project_id)
    _changed(ctx, conversation, conversation, "conversation.membership_changed")
    return {"conversation_revision": conversation.revision, "member": serialize(row, MEMBER_FIELDS)}


def portal_leave(ctx, conversation_id):
    projection, _, _ = _portal_access(ctx, conversation_id, write=True)
    # Writes operate on the authoritative object only after projection authorization.
    conversation = ctx.get(Conversation, projection.id, lock=True)
    ctx.version(conversation)
    row = ctx.db.scalar(
        select(Member)
        .where(Member.conversation_id == conversation.id, Member.principal_id == ctx.actor.id)
        .with_for_update()
    )
    row.active = False
    row.revision += 1
    conversation.revision += 1
    projection.revision = conversation.revision
    _project_member(ctx, conversation, row)
    access.bump_revision(ctx.db, conversation.project_id)
    _changed(ctx, conversation, conversation, "conversation.member_left")
    return {"id": conversation.id, "revision": conversation.revision, "left": True}


def _read_reference(db, actor, project_id, reference):
    from fde.assets.service import get_version
    from fde.delivery.service import (
        get_release,
        portal_file_version,
        portal_release,
        portal_requirement,
    )
    from fde.requirements.service import get_requirement, get_task

    kind, object_id = reference["kind"], reference["object_id"]
    customer = actor.kind == "customer"
    if kind in {"asset_version", "media"}:
        value = (
            portal_file_version(db, actor, object_id)
            if customer
            else get_version(db, actor, object_id)
        )
        if kind == "media" and reference.get("session_id"):
            from fde.capture.service import validate_media_anchor

            validate_media_anchor(
                db,
                actor,
                object_id,
                reference["session_id"],
                reference["track_id"],
                reference["start_ms"],
                reference["end_ms"],
            )
        if reference.get("transcript_version_id"):
            transcript = reference["transcript_version_id"]
            transcript_value = (
                portal_file_version(db, actor, transcript)
                if customer
                else get_version(db, actor, transcript)
            )
            if transcript_value["project_id"] != project_id:
                raise Problem(
                    403, "cross_project_reference", "Transcript does not belong to this project"
                )
    elif kind == "requirement_version":
        value = (
            portal_requirement(db, actor, object_id)
            if customer
            else get_requirement(db, actor, object_id)
        )
    elif kind == "task":
        if customer:
            raise Problem(
                403,
                "internal_reference",
                "Internal tasks cannot be referenced in customer conversations",
            )
        value = get_task(db, actor, object_id)
    elif kind == "release":
        value = (
            portal_release(db, actor, object_id) if customer else get_release(db, actor, object_id)
        )
    elif kind == "execution":
        from fde.execution.service import get_execution

        if customer:
            raise Problem(
                403,
                "internal_reference",
                "Execution records cannot be referenced in customer conversations",
            )
        value = get_execution(db, actor, object_id)
    else:
        raise Problem(422, "unsupported_reference", "Unsupported object reference")
    if value["project_id"] != project_id:
        raise Problem(
            403,
            "cross_project_reference",
            "Referenced object does not belong to this conversation project",
        )
    return reference


def _validate_references(ctx, conversation, references, members):
    for member in members:
        actor = _eligible_member(
            ctx.db, conversation.project_id, member.principal_id, conversation.kind
        )
        for reference in references:
            _read_reference(ctx.db, actor, conversation.project_id, reference)


def _message_view(ctx, row):
    result = serialize(row, MESSAGE_FIELDS)
    if row.deleted_at is not None:
        return {**result, "body": "", "references": [], "deleted": True}
    ctx.db.info.setdefault("message_guards", {})[row.id] = {
        "revision": row.revision,
        "portal": ctx.actor.kind == "customer",
    }
    references = []
    for reference in row.references:
        try:
            references.append(_read_reference(ctx.db, ctx.actor, row.project_id, reference))
        except Problem:
            # Do not include the restricted object's ID, title, location or media metadata.
            references.append({"restricted": True})
    return {**result, "references": references, "deleted": False}


def _project_message(ctx, conversation, message):
    if conversation.kind not in CUSTOMER_KINDS:
        return
    row = ctx.db.get(PortalMessage, message.id)
    fields = [
        "project_id",
        "conversation_id",
        "author_id",
        "body",
        "references",
        "edited_at",
        "deleted_at",
        "revision",
        "created_at",
    ]
    values = {key: getattr(message, key) for key in fields}
    if row is None:
        ctx.db.add(PortalMessage(id=message.id, **values))
    else:
        for key, value in values.items():
            setattr(row, key, value)


def send_message(ctx, conversation_id, data, *, portal=False):
    if portal:
        projection, _, _ = _portal_access(ctx, conversation_id, write=True)
        conversation = ctx.get(Conversation, projection.id, lock=True)
        members = _members(ctx.db, conversation.id)
    else:
        conversation, _, members = _internal_access(ctx, conversation_id, write=True, lock=True)
    references = [reference.model_dump(exclude_none=True) for reference in data.references]
    fingerprint = hashlib.sha256(
        json.dumps(
            {"body": data.body, "references": references}, sort_keys=True, ensure_ascii=False
        ).encode()
    ).hexdigest()
    existing = ctx.db.scalar(
        select(Message).where(
            Message.conversation_id == conversation.id,
            Message.author_id == ctx.actor.id,
            Message.client_message_id == data.client_message_id,
        )
    )
    if existing:
        if existing.fingerprint != fingerprint:
            raise Problem(
                409,
                "message_id_reused",
                "The same client message ID was used for different content",
            )
        return _message_view(ctx, existing)
    _validate_references(ctx, conversation, references, members)
    row = Message(
        project_id=conversation.project_id,
        conversation_id=conversation.id,
        author_id=ctx.actor.id,
        client_message_id=data.client_message_id,
        fingerprint=fingerprint,
        body=data.body,
        references=references,
    )
    ctx.db.add(row)
    ctx.db.flush()
    _project_message(ctx, conversation, row)
    _changed(ctx, conversation, row, "message.created")
    return _message_view(ctx, row)


def list_messages(ctx, conversation_id, after, limit):
    _, own, _ = _internal_access(ctx, conversation_id)
    query = (
        select(Message)
        .where(Message.conversation_id == conversation_id, Message.created_at >= own.history_since)
        .order_by(Message.id)
        .limit(limit + 1)
    )
    if after:
        query = query.where(Message.id > after)
    rows = ctx.db.scalars(query).all()
    return {
        "items": [_message_view(ctx, row) for row in rows[:limit]],
        "next_cursor": rows[limit - 1].id if len(rows) > limit else None,
        "last_read_id": own.last_read_id,
    }


def portal_messages(ctx, conversation_id, after, limit):
    _, own, _ = _portal_access(ctx, conversation_id)
    query = (
        select(PortalMessage)
        .where(
            PortalMessage.conversation_id == conversation_id,
            PortalMessage.created_at >= own.history_since,
        )
        .order_by(PortalMessage.id)
        .limit(limit + 1)
    )
    if after:
        query = query.where(PortalMessage.id > after)
    rows = ctx.db.scalars(query).all()
    return {
        "items": [_message_view(ctx, row) for row in rows[:limit]],
        "next_cursor": rows[limit - 1].id if len(rows) > limit else None,
        "last_read_id": own.last_read_id,
    }


def get_message(ctx, message_id):
    row = ctx.get(Message, message_id)
    _, own, _ = _internal_access(ctx, row.conversation_id)
    if row.created_at < own.history_since:
        raise Problem(404, "message_not_found", "Message is outside your visible history")
    return _message_view(ctx, row)


def portal_message(ctx, message_id):
    row = ctx.get(PortalMessage, message_id)
    _, own, _ = _portal_access(ctx, row.conversation_id)
    if row.created_at < own.history_since:
        raise Problem(404, "message_not_found", "Message is outside your visible history")
    return _message_view(ctx, row)


def notification_target(db, actor, message_id):
    """Authorize a message notification using only current membership and metadata."""
    if actor.kind == "customer":
        target = db.execute(
            select(
                PortalMessage.id,
                PortalMessage.revision,
                PortalMessage.project_id,
                PortalMessage.conversation_id,
                PortalMessage.created_at,
                PortalMessage.deleted_at,
            ).where(PortalMessage.id == message_id)
        ).first()
        member = None if target is None else db.scalar(
            select(PortalMember).where(
                PortalMember.conversation_id == target.conversation_id,
                PortalMember.principal_id == actor.id,
                PortalMember.active.is_(True),
            )
        )
    else:
        target = db.execute(
            select(
                Message.id,
                Message.revision,
                Message.project_id,
                Message.conversation_id,
                Message.created_at,
                Message.deleted_at,
            ).where(Message.id == message_id)
        ).first()
        member = None if target is None else db.scalar(
            select(Member).where(
                Member.conversation_id == target.conversation_id,
                Member.principal_id == actor.id,
                Member.active.is_(True),
            )
        )
    if (target is None or member is None or target.project_id != member.project_id
            or target.created_at < member.history_since):
        raise Problem(404, "message_not_found", "Message is outside your current visible history")
    access.authorize(db, actor, "private.read", target.project_id,
                     audience="private", participants=[actor.id])
    return {"id": target.id, "revision": target.revision, "project_id": target.project_id,
            "conversation_id": target.conversation_id, "deleted": target.deleted_at is not None}


def validate_cached_message(db, actor, message_id, revision, portal=False):
    """Fence cached content against current audience, history, revision and deletion."""
    if portal != (actor.kind == "customer"):
        raise Problem(403, "message_surface_mismatch", "Message entry point no longer matches this identity")
    target = notification_target(db, actor, message_id)
    if target["deleted"]:
        raise Problem(410, "cached_message_deleted", "The cached message has been deleted")
    if target["revision"] != revision:
        raise Problem(409, "cached_message_changed", "The cached message has changed; fetch its current version")
    return target


def revise_message(ctx, message_id, data=None, *, portal=False, delete=False):
    if portal:
        projected = ctx.get(PortalMessage, message_id)
        _portal_access(ctx, projected.conversation_id, write=True)
        conversation = ctx.get(Conversation, projected.conversation_id, lock=True)
        members = _members(ctx.db, conversation.id)
    else:
        peek = ctx.get(Message, message_id)
        conversation, _, members = _internal_access(
            ctx, peek.conversation_id, write=True, lock=True
        )
    row = ctx.get(Message, message_id, lock=True)
    if row.author_id != ctx.actor.id:
        raise Problem(
            403, "message_author_required", "Only the author can revise or delete this message"
        )
    ctx.version(row)
    if row.deleted_at:
        raise Problem(409, "message_deleted", "Deleted messages cannot be changed")
    ctx.db.add(
        MessageRevision(
            project_id=row.project_id,
            message_id=row.id,
            message_revision=row.revision,
            author_id=ctx.actor.id,
            body=row.body,
            references=row.references,
        )
    )
    if delete:
        from fde.identity.service import invalidate_message_responses

        row.body, row.references, row.deleted_at = "", [], utcnow()
        invalidate_message_responses(ctx.db, [row.id])
    else:
        references = [reference.model_dump(exclude_none=True) for reference in data.references]
        _validate_references(ctx, conversation, references, members)
        row.body, row.references, row.edited_at = data.body, references, utcnow()
    row.revision += 1
    _project_message(ctx, conversation, row)
    _changed(ctx, conversation, row, "message.deleted" if delete else "message.revised")
    return _message_view(ctx, row)


def mark_read(ctx, conversation_id, message_id, *, portal=False):
    if portal:
        projection, own, _ = _portal_access(ctx, conversation_id, write=True)
        message = ctx.get(PortalMessage, message_id)
        conversation = ctx.get(Conversation, projection.id)
    else:
        conversation, own, _ = _internal_access(ctx, conversation_id, write=True)
        message = ctx.get(Message, message_id)
    if message.conversation_id != conversation_id or message.created_at < own.history_since:
        raise Problem(404, "message_not_found", "Message is outside your visible history")
    member = ctx.get(Member, own.id, lock=True)
    ctx.version(member)
    if member.last_read_id and message.id < member.last_read_id:
        raise Problem(409, "read_cursor_regression", "Read cursor cannot move backwards")
    member.last_read_id = message.id
    member.revision += 1
    _project_member(ctx, conversation, member)
    _changed(ctx, conversation, member, "conversation.read", recipient_ids=[ctx.actor.id])
    return serialize(member, MEMBER_FIELDS)

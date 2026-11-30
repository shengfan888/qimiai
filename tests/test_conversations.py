"""Private audience, customer history and attachment authorization integration."""

from test_business import (
    _file_version,
    _headers,
    _member,
    _ok,
    _project,
    _publish_project,
)


def test_private_project_link_does_not_add_admin_and_message_revisions(client, actors, headers):
    project = _project(client, headers)
    _member(client, headers, actors, project, "editor", "editor")
    _member(client, headers, actors, project, "viewer", "viewer")
    conversation = _ok(
        client.post(
            f"/v1/projects/{project['id']}/conversations",
            json={
                "kind": "private",
                "title": "Private discussion",
                "principal_ids": [actors["viewer"].id],
            },
            headers=headers("editor"),
        )
    )
    assert (
        client.get(f"/v1/conversations/{conversation['id']}", headers=headers("admin")).status_code
        == 403
    )
    assert (
        _ok(client.get(f"/v1/projects/{project['id']}/conversations", headers=headers("admin")))[
            "items"
        ]
        == []
    )
    payload = {"client_message_id": "offline-message-1", "body": "Private design discussion"}
    original_headers = headers("editor")
    message = _ok(
        client.post(
            f"/v1/conversations/{conversation['id']}/messages",
            json=payload,
            headers=original_headers,
        )
    )
    repeated = _ok(
        client.post(
            f"/v1/conversations/{conversation['id']}/messages",
            json=payload,
            headers=headers("editor"),
        )
    )
    assert repeated["id"] == message["id"]
    assert (
        client.post(
            f"/v1/conversations/{conversation['id']}/messages",
            json={**payload, "body": "Different offline content"},
            headers=headers("editor"),
        ).status_code
        == 409
    )
    assert client.get(f"/v1/messages/{message['id']}", headers=headers("admin")).status_code == 403
    assert (
        client.patch(
            f"/v1/messages/{message['id']}",
            json={"body": "Not my message"},
            headers=_headers(headers, "viewer", message["revision"]),
        ).status_code
        == 403
    )
    edited = _ok(
        client.patch(
            f"/v1/messages/{message['id']}",
            json={"body": "Corrected discussion"},
            headers=_headers(headers, "editor", message["revision"]),
        )
    )
    assert edited["edited_at"] is not None
    assert (
        client.delete(
            f"/v1/messages/{message['id']}",
            headers=_headers(headers, "editor", message["revision"]),
        ).status_code
        == 409
    )
    deleted = _ok(
        client.delete(
            f"/v1/messages/{message['id']}", headers=_headers(headers, "editor", edited["revision"])
        )
    )
    assert deleted["deleted"] and deleted["body"] == "" and deleted["references"] == []
    visible = _ok(
        client.get(f"/v1/conversations/{conversation['id']}/messages", headers=headers("viewer"))
    )
    assert len(visible["items"]) == 1 and visible["items"][0]["deleted"]
    own = _ok(client.get(f"/v1/conversations/{conversation['id']}", headers=headers("viewer")))[
        "membership"
    ]
    receipt = _ok(
        client.post(
            f"/v1/conversations/{conversation['id']}/read",
            json={"message_id": message["id"]},
            headers=_headers(headers, "viewer", own["revision"]),
        )
    )
    assert receipt["last_read_id"] == message["id"]
    _ok(
        client.put(
            f"/v1/conversations/{conversation['id']}/members/{actors['editor'].id}",
            json={"active": False},
            headers=_headers(headers, "editor", conversation["revision"]),
        )
    )
    assert (
        client.post(
            f"/v1/conversations/{conversation['id']}/messages",
            json=payload,
            headers=original_headers,
        ).status_code
        == 410
    )


def test_customer_late_join_and_attachments_are_independently_authorized(client, actors, headers):
    project = _project(client, headers)
    _member(client, headers, actors, project, "editor", "editor")
    _member(client, headers, actors, project, "customer", "customer_confirmer")
    _member(client, headers, actors, project, "other_customer", "customer_submitter")
    _publish_project(client, headers, project)
    internal = _ok(
        client.post(
            f"/v1/projects/{project['id']}/conversations",
            json={
                "kind": "project_group",
                "title": "Internal",
                "principal_ids": [actors["editor"].id],
            },
            headers=headers("admin"),
        )
    )
    assert (
        client.put(
            f"/v1/conversations/{internal['id']}/members/{actors['customer'].id}",
            json={"active": True},
            headers=_headers(headers, revision=internal["revision"]),
        ).status_code
        == 422
    )
    assert (
        client.get(
            f"/v1/portal/conversations/{internal['id']}", headers=headers("customer")
        ).status_code
        == 404
    )

    conversation = _ok(
        client.post(
            f"/v1/projects/{project['id']}/conversations",
            json={
                "kind": "customer_group",
                "title": "Delivery discussion",
                "principal_ids": [actors["editor"].id],
                "history_mode": "since_join",
            },
            headers=headers("admin"),
        )
    )
    old_message = _ok(
        client.post(
            f"/v1/conversations/{conversation['id']}/messages",
            json={
                "client_message_id": "before-customer",
                "body": "Before the customer's membership",
            },
            headers=headers("admin"),
        )
    )
    _ok(
        client.put(
            f"/v1/conversations/{conversation['id']}/members/{actors['customer'].id}",
            json={"active": True},
            headers=_headers(headers, revision=conversation["revision"]),
        )
    )
    assert (
        _ok(
            client.get(
                f"/v1/portal/conversations/{conversation['id']}/messages",
                headers=headers("customer"),
            )
        )["items"]
        == []
    )
    assert (
        client.get(
            f"/v1/portal/messages/{old_message['id']}", headers=headers("customer")
        ).status_code
        == 404
    )
    assert (
        client.get(
            f"/v1/portal/conversations/{conversation['id']}", headers=headers("other_customer")
        ).status_code
        == 404
    )

    version = _file_version(project["id"], actors["admin"].id, b"fixed artifact")
    attachment = {
        "client_message_id": "unpublished-file",
        "body": "Review this",
        "references": [{"kind": "asset_version", "object_id": version["id"]}],
    }
    denied = client.post(
        f"/v1/conversations/{conversation['id']}/messages",
        json=attachment,
        headers=headers("editor"),
    )
    assert denied.status_code in {403, 404}, denied.text
    release = _ok(
        client.post(
            f"/v1/projects/{project['id']}/releases",
            json={"title": "Published file", "asset_version_ids": [version["id"]]},
            headers=headers("admin"),
        )
    )
    release = _ok(
        client.post(
            f"/v1/releases/{release['id']}/freeze",
            headers=_headers(headers, revision=release["revision"]),
        )
    )
    _ok(
        client.post(
            f"/v1/releases/{release['id']}/publish",
            headers=_headers(headers, revision=release["revision"]),
        )
    )
    message = _ok(
        client.post(
            f"/v1/conversations/{conversation['id']}/messages",
            json={**attachment, "client_message_id": "published-file"},
            headers=headers("editor"),
        )
    )
    visible = _ok(
        client.get(
            f"/v1/portal/conversations/{conversation['id']}/messages", headers=headers("customer")
        )
    )
    assert [item["id"] for item in visible["items"]] == [message["id"]]
    assert visible["items"][0]["references"][0]["object_id"] == version["id"]
    assert "storage_key" not in str(visible)
    _member(client, headers, actors, project, "customer", "customer_confirmer", active=False)
    assert (
        client.get(f"/v1/portal/messages/{message['id']}", headers=headers("customer")).status_code
        == 403
    )
    assert (
        client.get(
            f"/v1/portal/assets/versions/{version['id']}/download", headers=headers("customer")
        ).status_code
        == 404
    )


def test_customer_initiates_only_allowed_contact_and_cannot_guess_other_chat(
    client, actors, headers
):
    project = _project(client, headers)
    _member(client, headers, actors, project, "editor", "editor")
    _member(client, headers, actors, project, "customer", "customer_submitter")
    _member(client, headers, actors, project, "other_customer", "customer_submitter")
    _publish_project(client, headers, project)
    current = _ok(client.get(f"/v1/projects/{project['id']}", headers=headers("admin")))
    contact = _ok(
        client.put(
            f"/v1/projects/{project['id']}/customer-contacts/{actors['editor'].id}",
            json={"active": True},
            headers=_headers(headers, revision=current["revision"]),
        )
    )
    contacts = _ok(
        client.get(f"/v1/portal/projects/{project['id']}/contacts", headers=headers("customer"))
    )
    assert contacts["items"][0]["id"] == contact["id"]
    assert "email" not in contacts["items"][0]
    assert "principal_id" not in contacts["items"][0]
    assert (
        client.post(
            f"/v1/portal/projects/{project['id']}/conversations/private",
            json={"contact_id": actors["admin"].id},
            headers=headers("customer"),
        ).status_code
        == 404
    )
    conversation = _ok(
        client.post(
            f"/v1/portal/projects/{project['id']}/conversations/private",
            json={"contact_id": contact["id"]},
            headers=headers("customer"),
        )
    )
    message = _ok(
        client.post(
            f"/v1/portal/conversations/{conversation['id']}/messages",
            json={"client_message_id": "customer-request", "body": "Please clarify my question"},
            headers=headers("customer"),
        )
    )
    assert (
        client.get(
            f"/v1/portal/messages/{message['id']}", headers=headers("other_customer")
        ).status_code
        == 404
    )
    assert client.get(f"/v1/messages/{message['id']}", headers=headers("admin")).status_code == 403
    assert (
        _ok(client.get(f"/v1/messages/{message['id']}", headers=headers("editor")))["body"]
        == "Please clarify my question"
    )
    _ok(
        client.post(
            f"/v1/portal/conversations/{conversation['id']}/leave",
            headers=_headers(headers, "customer", conversation["revision"]),
        )
    )
    assert (
        client.get(f"/v1/portal/messages/{message['id']}", headers=headers("customer")).status_code
        == 404
    )


def test_deleted_portal_message_cannot_replay_send_or_edit_body(client, actors, headers):
    project = _project(client, headers)
    _member(client, headers, actors, project, "customer", "customer_confirmer")
    conversation = _ok(client.post(
        f"/v1/projects/{project['id']}/conversations",
        json={"kind": "customer_group", "title": "Customer messages", "principal_ids": [actors["customer"].id]},
        headers=headers("admin"),
    ))
    send_body = {"client_message_id": "erased-message", "body": "First confidential message body"}
    send_headers = headers("customer")
    message = _ok(client.post(f"/v1/portal/conversations/{conversation['id']}/messages",
                              json=send_body, headers=send_headers))
    edit_body = {"body": "Corrected confidential message body"}
    edit_headers = _headers(headers, "customer", message["revision"])
    edited = _ok(client.patch(f"/v1/portal/messages/{message['id']}",
                              json=edit_body, headers=edit_headers))
    assert client.post(f"/v1/portal/conversations/{conversation['id']}/messages",
                       json=send_body, headers=send_headers).status_code == 409
    delete_headers = _headers(headers, "customer", edited["revision"])
    deleted = _ok(client.delete(f"/v1/portal/messages/{message['id']}", headers=delete_headers))
    assert deleted["deleted"] and deleted["body"] == "" and deleted["references"] == []
    assert client.post(f"/v1/portal/conversations/{conversation['id']}/messages",
                       json=send_body, headers=send_headers).status_code == 410
    assert client.patch(f"/v1/portal/messages/{message['id']}",
                        json=edit_body, headers=edit_headers).status_code == 410
    # A cached empty deletion receipt remains replayable without restoring content.
    assert _ok(client.delete(f"/v1/portal/messages/{message['id']}", headers=delete_headers)) == deleted
    history = _ok(client.get(f"/v1/portal/conversations/{conversation['id']}/messages",
                             headers=headers("customer")))
    assert len(history["items"]) == 1 and history["items"][0]["deleted"]

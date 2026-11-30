from datetime import timedelta

from fde.core.db import SessionLocal, new_id, utcnow
from fde.execution.models import ExecutionRun


def ok(response):
    assert response.status_code == 200, response.text
    return response.json()


def test_agent_history_is_owner_scoped_permission_filtered_and_newest_first(client, headers, actors, project):
    other_project = ok(client.post("/v1/projects", headers=headers(), json={
        "name": "Temporary history access", "customer_org_id": project["customer_org_id"]}))
    membership = ok(client.put(f"/v1/projects/{other_project['id']}/members/{actors['editor'].id}",
        headers=headers(revision=other_project["revision"]), json={"role": "editor"}))

    def run(db, name, project_id):
        row = ExecutionRun(project_id=project_id, task_id=new_id(), owner_id=actors[name].id,
            device_id=actors[name].device_id, binding_id=new_id(), provider="native", agent="codex",
            state="ended", branch="history-fixture", expires_at=utcnow() - timedelta(days=1), generation=1)
        db.add(row)
        db.flush()
        return row.id

    with SessionLocal.begin() as db:
        oldest = run(db, "editor", project["id"])
        admin_oldest = run(db, "admin", project["id"])
        temporary = run(db, "editor", other_project["id"])
        middle = run(db, "editor", project["id"])
        newest = run(db, "editor", project["id"])
        admin_newest = run(db, "admin", other_project["id"])

    first = ok(client.get("/v1/agent-history", headers=headers("editor"), params={"limit": 2}))
    assert [row["id"] for row in first["items"]] == [newest, middle]
    assert all(row["owner_id"] == actors["editor"].id for row in first["items"])
    assert first["next_cursor"] == middle
    second = ok(client.get("/v1/agent-history", headers=headers("editor"),
                           params={"after": first["next_cursor"], "limit": 2}))
    assert [row["id"] for row in second["items"]] == [temporary, oldest]
    assert second["next_cursor"] is None
    # Project-wide administrative/read access does not expose another owner's directory.
    admin = ok(client.get("/v1/agent-history", headers=headers("admin")))
    assert [row["id"] for row in admin["items"]] == [admin_newest, admin_oldest]
    assert ok(client.get("/v1/agent-history", headers=headers("viewer")))["items"] == []

    ok(client.put(f"/v1/projects/{other_project['id']}/members/{actors['editor'].id}",
        headers=headers(revision=membership["project_revision"]), json={"role": "editor", "active": False}))
    current = ok(client.get("/v1/agent-history", headers=headers("editor")))
    assert [row["id"] for row in current["items"]] == [newest, middle, oldest]
    resumed = ok(client.get("/v1/agent-history", headers=headers("editor"),
                            params={"after": first["next_cursor"], "limit": 2}))
    assert [row["id"] for row in resumed["items"]] == [oldest]
    assert resumed["next_cursor"] is None

import json

from test_assets import commit, ok, verified_upload


def test_customer_export_only_published_data_and_recoverable_payload(client, headers, project):
    project_id = project["id"]
    ok(client.post(f"/v1/projects/{project_id}/milestones", headers=headers(),
                   json={"title": "INTERNAL_ONLY_SECRET_MILESTONE"}))
    ok(client.post(f"/v1/projects/{project_id}/publish-progress", headers=headers(revision=project["revision"]),
                   json={"summary": "客户验收进度", "milestone_ids": []}))
    version = ok(commit(client, headers, verified_upload(client, headers, project_id,
                         "可恢复的已发布交付原件".encode(), filename="交付.txt")))
    release = ok(client.post(f"/v1/projects/{project_id}/releases", headers=headers(),
                             json={"title": "固定交付", "asset_version_ids": [version["id"]]}))
    release = ok(client.post(f"/v1/releases/{release['id']}/freeze", headers=headers(revision=release["revision"])))
    release = ok(client.post(f"/v1/releases/{release['id']}/publish", headers=headers(revision=release["revision"])))
    exported = ok(client.get(f"/v1/portal/projects/{project_id}/export", headers=headers("customer")))
    assert len(exported["releases"]) == 1
    assert exported["releases"][0]["manifest_sha256"] == release["manifest_sha256"]
    assert "INTERNAL_ONLY_SECRET_MILESTONE" not in json.dumps(exported)
    assert "description" not in exported["project"]
    assert client.get(f"/v1/portal/projects/{project_id}/export", headers=headers("other_customer")).status_code == 403
    content = client.get(f"/v1/portal/assets/versions/{version['id']}/download", headers=headers("customer"))
    assert content.content == "可恢复的已发布交付原件".encode()

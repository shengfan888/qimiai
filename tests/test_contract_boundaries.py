"""Consumer contract and new read-boundary scenarios; no tests of trivial DTO constructors."""
from copy import deepcopy

import pytest
from fde.core.contract_checks import validate_contract
from fde.core.db import SessionLocal
from fde.identity.models import Principal
from fde.main import app
from test_assets import commit, ok, verified_upload
from test_business import _publish_project


def test_contract_rejects_unknown_success_and_documents_real_transports():
    spec = app.openapi()
    evidence = validate_contract(spec)
    assert evidence['json_successes'] > 180
    assert '302' in spec['paths']['/v1/auth/login']['get']['responses']
    assert '200' not in spec['paths']['/v1/auth/login']['get']['responses']
    assert 'text/event-stream' in spec['paths']['/v1/portal/events']['get']['responses']['200']['content']
    assert 'application/octet-stream' in spec['paths']['/v1/assets/versions/{version_id}/download']['get']['responses']['206']['content']
    broken = deepcopy(spec)
    broken['components']['schemas']['ProjectOutput']['properties']['name'] = {}
    with pytest.raises(ValueError, match='Unknown response schema'):
        validate_contract(broken)


def test_member_options_current_role_and_bindings_stay_within_authorized_scope(client, headers, actors, project):
    project_id = project['id']
    base = f'/v1/projects/{project_id}/member-options'
    with SessionLocal.begin() as db:
        outside = Principal(issuer='https://test.invalid', subject='unassigned-internal',
            email='private-directory@test.invalid', email_verified=True,
            display_name='Available colleague', kind='internal')
        db.add(outside)
        db.flush()
        outside_id = outside.id
    conversation = ok(client.get(base, headers=headers('viewer')))['items']
    assert {item['id'] for item in conversation} == {actors[name].id for name in ('admin', 'editor', 'viewer', 'customer')}
    assert all('email' not in item and 'issuer' not in item and 'subject' not in item for item in conversation)
    assert client.get(base, params={'purpose': 'membership'}, headers=headers('viewer')).status_code == 403
    assert client.get(base, params={'purpose': 'assignee'}, headers=headers('viewer')).status_code == 403
    assignees = ok(client.get(base, params={'purpose': 'assignee'}, headers=headers('editor')))['items']
    assert {item['id'] for item in assignees} == {actors['admin'].id, actors['editor'].id}
    directory = ok(client.get(base, params={'purpose': 'membership'}, headers=headers()))['items']
    assert outside_id in {item['id'] for item in directory}
    assert actors['other_customer'].id not in {item['id'] for item in directory}
    found = ok(client.get(base, params={'purpose': 'membership', 'q': 'Available'}, headers=headers()))['items']
    assert len(found) == 1 and found[0]['id'] == outside_id and found[0]['role'] is None
    assert ok(client.get('/v1/auth/me', headers=headers()))['is_admin'] is True
    assert ok(client.get('/v1/auth/me', headers=headers('viewer')))['is_admin'] is False
    assert ok(client.get(f'/v1/projects/{project_id}', headers=headers('viewer')))['my_role'] == 'viewer'
    _publish_project(client, headers, project)
    assert ok(client.get(f'/v1/portal/projects/{project_id}', headers=headers('customer')))['my_role'] == 'customer_confirmer'
    baseline = ok(client.get('/v1/portal/events/baseline', headers=headers('customer')))
    assert baseline['projects'] == [project_id] and isinstance(baseline['cursor'], int)
    assert ok(client.get('/v1/portal/events/baseline', headers=headers('other_customer')))['projects'] == []
    assert client.get('/v1/events/baseline', headers=headers('customer')).status_code == 401
    binding = ok(client.post('/v1/bindings', headers=headers(), json={
        'project_id': project_id, 'provider': 'local_pty', 'computer': 'test-device',
        'workspace': '/project', 'repository_remote': 'https://example.invalid/repo.git',
        'repository_id': 'repository-contract'}))
    listed = ok(client.get(f'/v1/projects/{project_id}/bindings', headers=headers('viewer')))
    assert [item['id'] for item in listed['items']] == [binding['id']]
    assert listed['items'][0]['workspace'] == '/project'
    other = ok(client.post('/v1/projects', headers=headers(), json={
        'name': 'Unrelated project', 'customer_org_id': project['customer_org_id']}))
    assert client.get(f"/v1/projects/{other['id']}/bindings", headers=headers('viewer')).status_code == 403
    assert client.get(f"/v1/projects/{other['id']}/member-options", headers=headers('viewer')).status_code == 403


def test_range_download_preserves_fixed_payload_and_portal_authorization(client, headers, project):
    payload = b'%PDF-1.7\n0123456789'
    version = ok(commit(client, headers, verified_upload(client, headers, project['id'], payload,
                       filename='fixed.pdf', media_type='application/pdf')))
    internal = f"/v1/assets/versions/{version['id']}/download"
    portal = f"/v1/portal/assets/versions/{version['id']}/download"
    response = client.get(internal, params={'inline': True}, headers=headers('viewer', Range='bytes=2-6'))
    assert response.status_code == 206 and response.content == payload[2:7]
    assert response.headers['content-range'] == f'bytes 2-6/{len(payload)}'
    assert response.headers['content-length'] == '5' and response.headers['accept-ranges'] == 'bytes'
    assert response.headers['content-type'] == 'application/pdf'
    assert response.headers['content-disposition'].startswith('inline;')
    etag = response.headers['etag']
    suffix = client.get(internal, headers=headers('viewer', Range='bytes=-4'))
    assert suffix.status_code == 206 and suffix.content == payload[-4:]
    mismatch = client.get(internal, headers=headers('viewer', Range='bytes=2-6', **{'If-Range': '"different"'}))
    assert mismatch.status_code == 200 and mismatch.content == payload
    matching = client.get(internal, headers=headers('viewer', Range='bytes=9-', **{'If-Range': etag}))
    assert matching.status_code == 206 and matching.content == payload[9:]
    invalid = client.get(internal, headers=headers('viewer', Range='bytes=999-1000'))
    assert invalid.status_code == 416 and invalid.headers['content-range'] == f'bytes */{len(payload)}'
    assert invalid.headers['content-type'] == 'application/problem+json'
    assert client.get(internal, headers=headers('viewer', Range='bytes=0-1,3-4')).status_code == 416
    assert client.get(portal, headers=headers('customer', Range='bytes=0-3')).status_code == 404
    _publish_project(client, headers, project)
    release = ok(client.post(f"/v1/projects/{project['id']}/releases", headers=headers(), json={
        'title': 'Fixed range delivery', 'asset_version_ids': [version['id']]}))
    frozen = ok(client.post(f"/v1/releases/{release['id']}/freeze", headers=headers(revision=release['revision'])))
    ok(client.post(f"/v1/releases/{release['id']}/publish", headers=headers(revision=frozen['revision'])))
    published = client.get(portal, headers=headers('customer', Range='bytes=0-3'))
    assert published.status_code == 206 and published.content == payload[:4]
    denied = client.get(portal, headers=headers('other_customer', Range='bytes=999-1000'))
    assert denied.status_code == 404 and 'content-range' not in denied.headers

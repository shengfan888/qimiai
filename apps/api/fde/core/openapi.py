from copy import deepcopy

from fde.core.responses import ProblemOutput

METHODS = {'get', 'post', 'put', 'patch', 'delete', 'head'}
PROBLEM_RESPONSE = {'description': 'Request rejected; the stable code identifies the failure.',
    'content': {'application/problem+json': {'schema': {'$ref': '#/components/schemas/ProblemOutput'}}}}
DOWNLOAD_HEADERS = {
    'Accept-Ranges': {'schema': {'type': 'string', 'const': 'bytes'}},
    'Content-Length': {'schema': {'type': 'integer', 'minimum': 0}},
    'Content-Disposition': {'schema': {'type': 'string'}},
    'ETag': {'schema': {'type': 'string'}, 'description': 'Strong SHA-256 validator for this immutable version.'},
}
DOWNLOAD_RESPONSES = {
    200: {'description': 'Authorized immutable file bytes.', 'content': {
        'application/octet-stream': {'schema': {'type': 'string', 'format': 'binary'}}},
        'headers': DOWNLOAD_HEADERS},
    206: {'description': 'One authorized byte range.', 'content': {
        'application/octet-stream': {'schema': {'type': 'string', 'format': 'binary'}}},
        'headers': {**DOWNLOAD_HEADERS, 'Content-Range': {'schema': {'type': 'string'}}}},
    416: {**PROBLEM_RESPONSE, 'description': 'Unsupported or unsatisfiable byte range.',
        'headers': {'Content-Range': {'schema': {'type': 'string'}},
                    'Accept-Ranges': {'schema': {'type': 'string', 'const': 'bytes'}}}},
}
for _code in (200, 206):
    for _media_type in ("application/pdf", "audio/*", "video/*", "image/png", "image/jpeg",
                        "image/gif", "image/webp", "image/avif"):
        DOWNLOAD_RESPONSES[_code]["content"][_media_type] = {
            "schema": {"type": "string", "format": "binary"}}
SSE_RESPONSES = {200: {'description': 'SSE data frames contain EventEnvelopeOutput. Cursor and authorization_changed frames contain no business content.',
    'content': {'text/event-stream': {'schema': {'type': 'string',
        'x-event-schema': {'$ref': '#/components/schemas/EventEnvelopeOutput'}}}},
    'headers': {'X-Accel-Buffering': {'schema': {'type': 'string', 'const': 'no'}}}}}
# Exact state-changing endpoints that call Context.version (directly or through services).
IF_MATCH_REQUIRED = {
    ('PATCH', '/v1/personas/{persona_id}'), ('PUT', '/v1/projects/{project_id}/brief'),
    ('POST', '/v1/projects/{project_id}/brief/proposals/{proposal_id}/decision'),
    ('PATCH', '/v1/materials/{material_id}'), ('POST', '/v1/materials/{material_id}/assign'),
    ('PATCH', '/v1/projects/{project_id}'), ('PUT', '/v1/projects/{project_id}/members/{principal_id}'),
    ('PATCH', '/v1/milestones/{milestone_id}'), ('POST', '/v1/projects/{project_id}/publish-progress'),
    ('PUT', '/v1/projects/{project_id}/customer-contacts/{principal_id}'),
    ('POST', '/v1/submissions/{submission_id}/clarifications'),
    ('POST', '/v1/portal/submissions/{submission_id}/clarifications'),
    ('POST', '/v1/requirements/{version_id}/versions'), ('POST', '/v1/requirements/{version_id}/state'),
    ('POST', '/v1/requirements/{version_id}/team-confirm'), ('POST', '/v1/requirements/{version_id}/publish'),
    ('PATCH', '/v1/tasks/{task_id}'), ('POST', '/v1/tasks/{task_id}/commits'),
    ('POST', '/v1/scope-changes/{scope_id}/decision'), ('POST', '/v1/material-requests/{request_id}/close'),
    ('PUT', '/v1/releases/{release_id}'), ('POST', '/v1/releases/{release_id}/freeze'),
    ('POST', '/v1/releases/{release_id}/publish'), ('POST', '/v1/portal/requirements/{version_id}/confirm'),
    ('POST', '/v1/portal/releases/{release_id}/acceptance'),
    ('PUT', '/v1/conversations/{conversation_id}/members/{principal_id}'),
    ('POST', '/v1/portal/conversations/{conversation_id}/leave'),
    ('PATCH', '/v1/messages/{message_id}'), ('DELETE', '/v1/messages/{message_id}'),
    ('PATCH', '/v1/portal/messages/{message_id}'), ('DELETE', '/v1/portal/messages/{message_id}'),
    ('POST', '/v1/conversations/{conversation_id}/read'), ('POST', '/v1/portal/conversations/{conversation_id}/read'),
    ('POST', '/v1/uploads/{upload_id}/complete'), ('POST', '/v1/portal/uploads/{upload_id}/complete'),
    ('POST', '/v1/assets/{asset_id}/restore'), ('PATCH', '/v1/assets/{asset_id}'),
    ('DELETE', '/v1/assets/{asset_id}'), ('PUT', '/v1/assets/{asset_id}/retention'),
    ('POST', '/v1/capture/segments/{segment_id}/cloud-confirm'), ('POST', '/v1/capture/sessions/{session_id}/stop'),
    ('POST', '/v1/inbox/{item_id}/candidates'), ('POST', '/v1/inbox/{item_id}/candidates/{candidate_id}/confirm'),
    ('POST', '/v1/sync/roots/{root_id}/baseline'), ('POST', '/v1/sync/roots/{root_id}/acknowledge'),
    ('POST', '/v1/sync/roots/{root_id}/cursor'), ('POST', '/v1/jobs/{job_id}/cancel'),
    ('DELETE', '/v1/devices/{device_id}'), ('POST', '/v1/executions/{run_id}/observations'),
    ('POST', '/v1/code-links/{link_id}/claim'), ('PUT', '/v1/projects/{project_id}/ai-policy'),
    ('POST', '/v1/model-invocations/{invocation_id}/reconcile'),
    ('POST', '/v1/agent-runs/{run_id}/cancel'), ('POST', '/v1/agent-runs/{run_id}/confirm'),
    ('POST', '/v1/notifications/{notification_id}/read'), ('POST', '/v1/notifications/{notification_id}/resolve'),
    ('POST', '/v1/portal/notifications/{notification_id}/read'),
    ('PUT', '/v1/notifications/email-preference'), ('PUT', '/v1/portal/notifications/email-preference'),
    ('POST', '/v1/ingestion/results/{result_id}/adopt'),
    ('POST', '/v1/search/indexes/{generation_id}/activate'),
    ('POST', '/v1/devices/{device_id}/telemetry'),
}
IF_MATCH_CONDITIONAL = {
    ('POST', '/v1/uploads/{upload_id}/commit'): 'Required when replacing an existing asset; supply its current revision.',
    ('POST', '/v1/portal/uploads/{upload_id}/commit'): 'Required when replacing an existing asset; supply its current revision.',
    ('POST', '/v1/execution-identities'): 'Required when updating an existing device identity report.',
}


def header(params, name, *, required=False, description=None, schema=None):
    if any(p.get('in') == 'header' and p.get('name', '').lower() == name.lower() for p in params):
        return
    params.append({'name': name, 'in': 'header', 'required': required,
                   'schema': schema or {'type': 'string'}, **({'description': description} if description else {})})


def enrich_schema(schema):
    if schema.get("x-fde-contract-version") == 2:
        return schema

    def normalize(node):
        if isinstance(node, dict):
            variants = node.get("anyOf")
            if isinstance(variants, list) and len(variants) == 2:
                nulls = [item for item in variants if item == {"type": "null"}]
                values = [item for item in variants if isinstance(item, dict) and item.get("type")
                          in {"string", "integer", "number", "boolean", "array", "object"}]
                if len(nulls) == 1 and len(values) == 1:
                    # Equivalent OAS 3.1 nullable form accepted by both official generators.
                    value = values[0]
                    node.pop("anyOf")
                    node.update(value)
                    node["type"] = [value["type"], "null"]
            integer_type = node.get("type") == "integer" or node.get("type") == ["integer", "null"]
            if integer_type:
                node.setdefault("format", "int64")
                for key in ("minimum", "maximum", "exclusiveMinimum", "exclusiveMaximum"):
                    if isinstance(node.get(key), float) and node[key].is_integer():
                        # Pydantic's JSON-schema exporter rounds the Int64 maximum to
                        # 2**63 as a float. Preserve the exact bound used by Field validation.
                        if key == "maximum" and node[key] == float(2**63 - 1):
                            node[key] = 2**63 - 1
                        else:
                            node[key] = int(node[key])
            for child in node.values():
                normalize(child)
        elif isinstance(node, list):
            for child in node:
                normalize(child)
    normalize(schema)
    components = schema.setdefault("components", {})
    models = components.setdefault("schemas", {})
    problem = ProblemOutput.model_json_schema(ref_template="#/components/schemas/{model}")
    models.update(problem.pop("$defs", {}))
    models["ProblemOutput"] = problem
    normalize(models)
    components["securitySchemes"] = {
        "DeviceToken": {"type": "http", "scheme": "bearer"},
        "InternalSession": {"type": "apiKey", "in": "cookie", "name": "fde_internal"},
        "PortalSession": {"type": "apiKey", "in": "cookie", "name": "fde_portal"}}
    for path, methods in schema["paths"].items():
        for method, operation in methods.items():
            if method not in METHODS:
                continue
            if "x-permission" not in operation:
                raise RuntimeError(f"Unclassified route: {method} {path}")
            public = operation.get("x-public")
            portal = path.startswith("/v1/portal")
            write = method in {"post", "put", "patch", "delete"}
            admin = (operation["x-permission"]["action"] == "admin.manage"
                     or path.startswith("/v1/admin")
                     or path in {"/v1/auth/admin/unlock", "/v1/auth/admin/lock"})
            device_only = operation.get("x-device-id-param") or operation.get("x-device-only")
            browser_only = operation.get("x-browser-only")
            if not public:
                operation["security"] = ([{"InternalSession": []}] if admin or browser_only else
                    [{"DeviceToken": []}] if device_only else
                    [{"PortalSession": []}] if portal else
                    [{"DeviceToken": []}, {"InternalSession": []}] +
                    ([{"PortalSession": []}] if path.startswith("/v1/auth") else []))
            params = operation.setdefault("parameters", [])
            if not public:
                header(params, "X-FDE-Principal", description="Optional expected principal ID. A different authenticated identity rejects the request before cached or new effects.")
            if write and not operation.get("x-no-idempotency"):
                header(params, "Idempotency-Key", required=True,
                       schema={"type": "string", "minLength": 8, "maxLength": 200})
            if write and not public and not device_only:
                header(params, "X-CSRF-Token", required=portal or admin or bool(browser_only),
                       description="Required for cookie-authenticated writes; device bearer requests do not use CSRF.")
            key = (method.upper(), path)
            if key in IF_MATCH_REQUIRED or key in IF_MATCH_CONDITIONAL:
                header(params, "If-Match", required=key in IF_MATCH_REQUIRED,
                    description=IF_MATCH_CONDITIONAL.get(key, "Current object revision, optionally quoted. First email preference, AI policy, or device telemetry uses 0."))
            if path in {"/v1/events", "/v1/portal/events"}:
                header(params, "Last-Event-ID", description="Last consumed durable event position.")
                params.append({"name": "cursor", "in": "query", "required": False,
                               "schema": {"type": "integer", "minimum": 0}})
            if path.endswith("/download"):
                header(params, "Range", description="One bytes=start-end, bytes=start- or bytes=-suffix range.")
                header(params, "If-Range", description="Strong immutable-version ETag; a mismatch returns the complete 200 response.")
            responses = operation.setdefault("responses", {})
            for code in ("400", "401", "403", "404", "409", "410", "413", "422", "425", "428", "429", "500", "503", "504"):
                responses[code] = deepcopy(PROBLEM_RESPONSE)
            responses["default"] = deepcopy(PROBLEM_RESPONSE)
            for code, response in responses.items():
                headers = response.setdefault("headers", {})
                headers.setdefault("X-Correlation-ID", {"schema": {"type": "string"}})
                headers.setdefault("Cache-Control", {"schema": {"type": "string"}})
                if write and not operation.get("x-no-idempotency") and code.startswith("2"):
                    headers["Idempotency-Replayed"] = {"schema": {"type": "string", "const": "true"},
                        "description": "Present only for an authorized replay of the original result."}
                if code == "302":
                    headers["Location"] = {"schema": {"type": "string", "format": "uri"}}
                if path in {"/v1/auth/login", "/v1/auth/native/start", "/v1/auth/callback", "/v1/auth/logout", "/v1/auth/handoffs/exchange", "/v1/auth/admin/unlock"} and (code.startswith("2") or code == "302"):
                    headers["Set-Cookie"] = {"schema": {"type": "string"}, "description": "HttpOnly session/login cookie, or cookie removal."}
    schema["x-fde-contract-version"] = 2
    return schema

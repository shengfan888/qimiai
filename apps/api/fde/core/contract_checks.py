"""Static public contract checks used by export and CI; no database access."""

from fde.core.openapi import METHODS


def resolve(spec, schema):
    while "$ref" in schema:
        reference = schema["$ref"]
        if not reference.startswith("#/components/schemas/"):
            raise ValueError(f"Unsupported schema reference: {reference}")
        schema = spec["components"]["schemas"][reference.rsplit("/", 1)[1]]
    return schema


def root_fields(spec, schema):
    schema = resolve(spec, schema)
    fields = set(schema.get("properties", {}))
    for keyword in ("anyOf", "oneOf", "allOf"):
        for member in schema.get(keyword, []):
            fields |= root_fields(spec, member)
    return fields


def _typed(spec, schema, context, visited):
    if not isinstance(schema, dict) or not schema:
        raise ValueError(f"Unknown response schema at {context}")
    if "$ref" in schema:
        reference = schema["$ref"]
        if reference in visited:
            return
        return _typed(spec, resolve(spec, schema), context, visited | {reference})
    variants = [member for key in ("anyOf", "oneOf", "allOf") for member in schema.get(key, [])]
    if variants:
        for member in variants:
            _typed(spec, member, context, visited)
        return
    kind = schema.get("type")
    types = kind if isinstance(kind, list) else [kind]
    if kind is None and not ("enum" in schema or "const" in schema):
        raise ValueError(f"Untyped response at {context}")
    if "array" in types:
        _typed(spec, schema.get("items"), context + "[]", visited)
    if "object" in types:
        properties = schema.get("properties", {})
        additional = schema.get("additionalProperties", True)
        if not properties and not isinstance(additional, dict):
            raise ValueError(f"Empty/unbounded response object at {context}")
        if additional is True:
            raise ValueError(f"Unconstrained response properties at {context}")
        for name, child in properties.items():
            _typed(spec, child, context + "." + name, visited)
        if isinstance(additional, dict):
            _typed(spec, additional, context + ".*", visited)


def validate_contract(spec):
    """Reject newly unclassified routes and empty/unknown success DTOs, including nested items."""
    operations = json_successes = 0
    for path, methods in spec["paths"].items():
        for method, operation in methods.items():
            if method not in METHODS:
                continue
            operations += 1
            if "x-permission" not in operation:
                raise ValueError(f"Unclassified route: {method} {path}")
            success = [(code, item) for code, item in operation.get("responses", {}).items()
                       if code.startswith("2") or code == "302"]
            if not success:
                raise ValueError(f"Missing success response: {method} {path}")
            for code, response in success:
                if code == "302":
                    if "Location" not in response.get("headers", {}):
                        raise ValueError(f"Redirect without Location: {method} {path}")
                    continue
                content = response.get("content", {})
                if not content:
                    raise ValueError(f"Missing success media type: {method} {path}")
                for media, item in content.items():
                    _typed(spec, item.get("schema"), f"{method} {path} {code} {media}", set())
                    if media == "application/json":
                        if not root_fields(spec, item["schema"]):
                            raise ValueError(f"Business JSON requires named fields: {method} {path}")
                        json_successes += 1
            for code, response in operation["responses"].items():
                if code == "default" or code[0] in "45":
                    if set(response.get("content", {})) != {"application/problem+json"}:
                        raise ValueError(f"Inconsistent problem response: {method} {path} {code}")
    return {"operations": operations, "json_successes": json_successes}

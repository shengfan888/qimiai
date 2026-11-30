"""Freeze the initial migration before its first release; later changes require new migrations."""
from pathlib import Path

from fde.core.db import Base, load_models
from sqlalchemy.dialects import postgresql
from sqlalchemy.schema import CreateIndex, CreateTable

load_models()
dialect = postgresql.dialect()
schemas = sorted({table.schema for table in Base.metadata.tables.values()})
statements = ["CREATE EXTENSION IF NOT EXISTS pg_trgm", "CREATE EXTENSION IF NOT EXISTS vector"]
statements += [f'CREATE SCHEMA IF NOT EXISTS "{schema}"' for schema in schemas]
for table in Base.metadata.sorted_tables:
    statements.append(str(CreateTable(table).compile(dialect=dialect)).strip())
    for index in sorted(table.indexes, key=lambda idx: idx.name):
        statements.append(str(CreateIndex(index).compile(dialect=dialect)))
statements += [
    "INSERT INTO notifications.event_state (id,last_position,floor_position) VALUES (1,0,0)",
    "INSERT INTO processing.runtime_state (id,generation,recovery_mode) VALUES (1,1,false)",
    """CREATE FUNCTION audit.reject_mutation() RETURNS trigger LANGUAGE plpgsql AS $$
       BEGIN RAISE EXCEPTION 'audit records are append-only'; END; $$""",
    """CREATE TRIGGER audit_immutable BEFORE UPDATE OR DELETE ON audit.records
       FOR EACH ROW EXECUTE FUNCTION audit.reject_mutation()""",
]
path = Path(__file__).resolve().parents[1] / "infra/migrations/versions/001_initial.sql"
if path.exists():
    raise SystemExit("Initial schema is already frozen; add a forward migration instead")
path.parent.mkdir(parents=True, exist_ok=True)
path.write_text("-- Frozen initial schema. New deployed changes use a new migration.\n\n"
                + ";\n\n".join(statements) + ";\n")
print(f"Frozen {len(Base.metadata.tables)} tables in {len(schemas)} schemas")

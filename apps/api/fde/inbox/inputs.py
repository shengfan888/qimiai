from pydantic import Field

from fde.core.api import Schema


class ItemEdit(Schema):
    title: str = Field(default=None, min_length=1, max_length=255)
    note: str = Field(default=None, max_length=100000)
    source_reference: str | None = Field(default=None, max_length=2048)

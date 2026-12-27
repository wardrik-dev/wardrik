"""The generated types against the examples in the protocol's schemas."""

from __future__ import annotations

from typing import Any

import pytest
from pydantic import TypeAdapter

from scripts import generate
from wardrik import types

SCHEMAS = [
    *((generate.def_title(name), schema) for name, schema in generate.DEFS.items()),
    *((generate.title_of(generate.URN + name), generate.read(name)) for name in generate.RESOURCES),
    *((generate.title_of(generate.URN + name), generate.read(name)) for name in generate.EVENTS),
    *((generate.pascal(name), schema) for name, schema in generate.DAEMON_SCHEMAS.items()),
]
# Its examples have the computer's name, which the request has in its path.
NAMED_EXAMPLES = {"ComputerInput"}
EXAMPLES = [
    pytest.param(name, example, id=f"{name}-{index}")
    for name, schema in SCHEMAS
    for index, example in enumerate(schema.get("examples", []))
    if name not in NAMED_EXAMPLES
]


def test_every_schema_has_a_type() -> None:
    assert [name for name, _schema in SCHEMAS if not hasattr(types, name)] == []


@pytest.mark.parametrize(("name", "example"), EXAMPLES)
def test_an_example_fits_its_type(name: str, example: Any) -> None:
    adapter: TypeAdapter[Any] = TypeAdapter(getattr(types, name))
    adapter.validate_python(example, strict=True, extra="forbid")


def test_the_generated_modules_are_current() -> None:
    stale = [
        name
        for name, source in generate.make_files().items()
        if (generate.PACKAGE / name).read_text() != source
    ]
    assert stale == []

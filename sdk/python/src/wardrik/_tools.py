"""Functions that agents call."""

from __future__ import annotations

import asyncio
import inspect
import math
import threading
from collections.abc import Callable, Mapping
from dataclasses import dataclass, field
from typing import Any, NotRequired, TypeVar, get_type_hints

from pydantic import ConfigDict, TypeAdapter, ValidationError, with_config
from pydantic_core import to_json, to_jsonable_python
from typing_extensions import TypedDict

Function = TypeVar("Function", bound=Callable[..., Any])


@dataclass(slots=True)
class ToolContext:
    """What a tool knows about a call. Annotate a parameter with this class to get it."""

    agent: str | None
    """The calling agent's ID. The server sets it, never the model."""

    run: str | None
    """The run that the call is part of."""

    idempotency_key: str | None
    """The same each time the server runs this call. Pass it to whatever the tool changes."""

    cancelled: threading.Event = field(default_factory=threading.Event)
    """Set when the server stops waiting for the call. An `async` tool is cancelled as well."""

    _cost_usd: float | None = None

    def cost(self, usd: float) -> None:
        """Report what the call cost, in US dollars.

        Each report adds to the call's total, and the total counts toward the agent's budget. Raises
        a `ValueError` for an amount that is negative or isn't finite.
        """
        if not math.isfinite(usd) or usd < 0:
            raise ValueError(f"A cost is a number of US dollars, at least 0, not {usd}.")
        self._cost_usd = (self._cost_usd or 0) + usd


@dataclass(frozen=True, slots=True)
class Tool:
    """A function, and how agents see it."""

    function: Callable[..., Any]
    arguments: TypeAdapter[dict[str, Any]]
    context_names: tuple[str, ...]
    description: Mapping[str, Any]
    """The tool as MCP's `tools/list` gives it."""

    @property
    def name(self) -> str:
        return str(self.description["name"])

    @classmethod
    def from_function(
        cls,
        function: Callable[..., Any],
        *,
        name: str | None,
        title: str | None,
        description: str | None,
        read_only: bool,
        idempotent: bool,
        timeout: float | None,
        max_result_bytes: int | None,
    ) -> Tool:
        name = name or function.__name__
        hints = get_type_hints(function, include_extras=True)
        contexts = tuple(each for each, hint in hints.items() if hint is ToolContext)
        arguments = build_arguments(function, name, hints, contexts)
        limits = {
            "timeoutMs": None if timeout is None else round(timeout * 1000),
            "maxResultBytes": max_result_bytes,
        }
        listed = {
            "name": name,
            "title": title,
            "description": description or inspect.getdoc(function),
            "inputSchema": arguments.json_schema(),
            "annotations": {"readOnlyHint": read_only, "idempotentHint": idempotent},
            "_meta": drop_none(limits) or None,
        }
        return cls(function, arguments, contexts, drop_none(listed))

    async def call(self, arguments: Mapping[str, Any], context: ToolContext) -> dict[str, Any]:
        """Run the function, and return MCP's `CallToolResult`. A failed call is a result too."""
        try:
            result = build_result(await self._run(arguments, context))
        except ValidationError as error:
            result = build_failure(describe_invalid(error))
        except Exception as error:
            result = build_failure(str(error) or type(error).__name__)
        if context._cost_usd is None:
            return result
        return {**result, "_meta": {"costUsd": context._cost_usd}}

    async def _run(self, arguments: Mapping[str, Any], context: ToolContext) -> Any:
        given = self.arguments.validate_python(dict(arguments))
        given = {**given, **dict.fromkeys(self.context_names, context)}
        if inspect.iscoroutinefunction(self.function):
            return await self.function(**given)
        return await asyncio.to_thread(self.function, **given)


def build_arguments(
    function: Callable[..., Any], tool: str, hints: Mapping[str, Any], contexts: tuple[str, ...]
) -> TypeAdapter[dict[str, Any]]:
    """Return what checks the function's arguments. An argument with a default can be left out."""
    fields: dict[str, Any] = {}
    for name, parameter in inspect.signature(function).parameters.items():
        if name in contexts:
            continue
        if parameter.kind not in (parameter.POSITIONAL_OR_KEYWORD, parameter.KEYWORD_ONLY):
            raise TypeError(f"The tool {tool} can't take {parameter}. Name each argument.")
        hint = hints.get(name, Any)
        fields[name] = hint if parameter.default is parameter.empty else NotRequired[hint]

    make_shape: Any = TypedDict
    return TypeAdapter(with_config(ConfigDict(extra="forbid"))(make_shape(tool, fields)))


def build_result(value: object) -> dict[str, Any]:
    if value is None:
        return {"content": []}
    if isinstance(value, str):
        return {"content": [{"type": "text", "text": value}]}

    result: dict[str, Any] = {"content": [{"type": "text", "text": to_json(value).decode()}]}
    plain = to_jsonable_python(value)
    if isinstance(plain, dict):
        result["structuredContent"] = plain
    return result


def build_failure(message: str) -> dict[str, Any]:
    return {"isError": True, "content": [{"type": "text", "text": message}]}


def describe_invalid(error: ValidationError) -> str:
    """Say which arguments are wrong, in lines that the model can act on."""
    problems = error.errors(include_url=False, include_context=False)
    return "\n".join(f"{'.'.join(map(str, each['loc']))}: {each['msg']}" for each in problems)


def drop_none(fields: Mapping[str, Any]) -> dict[str, Any]:
    return {name: value for name, value in fields.items() if value is not None}

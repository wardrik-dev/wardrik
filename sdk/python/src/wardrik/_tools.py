"""Functions that agents call."""

from __future__ import annotations

import asyncio
import inspect
import math
import threading
from collections.abc import Callable, Mapping, Sequence
from dataclasses import dataclass, field, replace
from typing import Any, Literal, NoReturn, NotRequired, TypeAlias, TypeVar, get_type_hints

from pydantic import ConfigDict, TypeAdapter, ValidationError, with_config
from pydantic_core import to_json, to_jsonable_python
from typing_extensions import TypedDict

Function = TypeVar("Function", bound=Callable[..., Any])


class Denial(Exception):
    """What `ToolContext.deny` raises. Don't catch it."""


class Confirmation(Exception):
    """What `ToolContext.confirm` raises before a person confirms the call. Don't catch it."""

    def __init__(self, message: str, phrase: str | None = None) -> None:
        super().__init__(message)
        self.message = message
        self.phrase = phrase


@dataclass(slots=True)
class ToolContext:
    """What a tool knows about a call. Annotate a parameter with this class to get it."""

    agent: str | None
    """The calling agent's ID. The server sets it, never the model."""

    run: str | None
    """The run that the call is part of."""

    idempotency_key: str | None
    """The same each time the server runs this call. Pass it to whatever the tool changes."""

    id: str | None = None
    """The call's ID. It stays the same when the call runs again, for example after a
    confirmation."""

    name: str | None = None
    """The call's name: the tool's own name, or, in an app policy, the name of the call that the
    policy decides, such as `crm/delete_subscriber`."""

    conversation: str | None = None
    """The conversation that the call is part of, or `None` for the agent's main conversation."""

    user: str | None = None
    """The person that the call acts for.

    A worker that runs with an app token gets the ID that your app names with `user`, such as
    `cust_42`.
    A worker that runs with a `user:` token gets the whole ID, such as `acme/@ana`.
    """

    metadata: dict[str, Any] = field(default_factory=dict)
    """The `metadata` that your app attached to the message that started the run."""

    confirmed: bool = False
    """`True` when a person approved this call's `confirm`, so the call runs again."""

    cancelled: threading.Event = field(default_factory=threading.Event)
    """Set when the server stops waiting for the call. An `async` tool is cancelled as well.

    It is never set for a call that comes through `handler`.
    """

    _cost_usd: float | None = None

    _labels: list[str] = field(default_factory=list)

    def deny(self, reason: str) -> NoReturn:
        """Refuse the call. The model reads `reason` as the call's denial.

        It raises, so nothing after it runs. Don't catch what it raises.
        """
        raise Denial(reason)

    def confirm(self, message: str, *, phrase: str | None = None) -> None:
        """Ask a person to confirm the call, showing them `message`, unless they already did.

        The first time, it raises, so nothing after it runs, and the call waits for the person. If
        they approve, the call runs again with `confirmed` set, and `confirm` returns. If they deny,
        the model reads their reason. Code before `confirm` runs on both runs, so call it before the
        tool changes anything.

        Pass `phrase` for a call that can't be undone. The person must type the phrase to approve
        the call, and every surface that approves calls asks for it.
        """
        if not self.confirmed:
            raise Confirmation(message, phrase)

    def label(self, name: str) -> None:
        """Label the call's result, such as `"outside"` for content from strangers.

        Content from strangers is an email body, a web page or a file that someone uploaded. After a
        result labelled `"outside"`, the agent's gated calls need a person's approval, unless the
        policy lists them under `allow_after`. Label a result only when it holds such content. To
        label every result of the tool, pass `open_world=True` to `tool`.
        """
        if name not in self._labels:
            self._labels.append(name)

    def cost(self, usd: float) -> None:
        """Report what the call cost, in US dollars.

        Each report adds to the call's total, and the total counts toward the agent's budget. Raises
        a `ValueError` for an amount that is negative or isn't finite.
        """
        if not math.isfinite(usd) or usd < 0:
            raise ValueError(f"A cost is a number of US dollars, at least 0, not {usd}.")
        self._cost_usd = (self._cost_usd or 0) + usd


@dataclass(frozen=True, slots=True, kw_only=True)
class OkOutcome:
    """The call ran. `value` is what the function returned."""

    value: Any
    status: Literal["ok"] = "ok"
    labels: tuple[str, ...] = ()
    """The labels that the call put on its result with `ToolContext.label`, such as `"outside"`."""


@dataclass(frozen=True, slots=True, kw_only=True)
class DeniedOutcome:
    """The tool refused the call with `ToolContext.deny`. The model reads `reason`."""

    reason: str
    status: Literal["denied"] = "denied"
    labels: tuple[str, ...] = ()
    """The labels that the call put on its result with `ToolContext.label`."""


@dataclass(frozen=True, slots=True, kw_only=True)
class ConfirmOutcome:
    """The tool asked a person to confirm the call with `ToolContext.confirm`, showing `message`."""

    message: str
    phrase: str | None = None
    """What the person types to approve the call, when `confirm` was given a `phrase`."""
    status: Literal["confirm"] = "confirm"
    labels: tuple[str, ...] = ()
    """The labels that the call put on its result with `ToolContext.label`."""


@dataclass(frozen=True, slots=True, kw_only=True)
class FailedOutcome:
    """The call failed. The model reads `error`."""

    error: str
    status: Literal["failed"] = "failed"
    labels: tuple[str, ...] = ()
    """The labels that the call put on its result with `ToolContext.label`."""


ToolOutcome: TypeAlias = OkOutcome | DeniedOutcome | ConfirmOutcome | FailedOutcome
"""What a tool's call came to."""


TOOL = "__wardrik_tool__"


@dataclass(frozen=True, slots=True)
class Tool:
    """A function, and how agents see it."""

    function: Callable[..., Any]
    arguments: TypeAdapter[dict[str, Any]]
    context_names: tuple[str, ...]
    description: Mapping[str, Any]
    """The tool's entry in MCP's `tools/list`."""

    before: tuple[Callable[..., Any], ...] = ()
    """Run before the function, in order, with the arguments each names, to `deny` or `confirm`."""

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
        open_world: bool = False,
        timeout: float | None = None,
        max_result_bytes: int | None = None,
        before: Sequence[Callable[..., Any]] = (),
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
            "annotations": {
                "readOnlyHint": read_only,
                "idempotentHint": idempotent,
                "openWorldHint": open_world,
            },
            "_meta": drop_none(limits) or None,
        }
        return cls(function, arguments, contexts, drop_none(listed), tuple(before))

    @classmethod
    def from_policy(
        cls,
        function: Callable[..., Any],
        *,
        patterns: Sequence[str],
        name: str | None,
        description: str | None,
        before: Sequence[Callable[..., Any]] = (),
    ) -> Tool:
        """Return an app policy: a tool that agents never get, which decides calls by `patterns`.

        The function takes the arguments of the held call that it names. It ignores the others.
        """
        if not patterns:
            raise ValueError("An app policy needs at least one pattern of the calls it decides.")
        name = name or function.__name__
        hints = get_type_hints(function, include_extras=True)
        contexts = tuple(each for each, hint in hints.items() if hint is ToolContext)
        arguments = build_arguments(function, name, hints, contexts, extra="ignore")
        listed = {
            "name": name,
            "description": description
            or inspect.getdoc(function)
            or f"Decides how a person is asked about {', '.join(patterns)}.",
            "inputSchema": {"type": "object"},
            "_meta": {"policy": list(patterns)},
        }
        return cls(function, arguments, contexts, listed, tuple(before))

    async def call(self, arguments: Mapping[str, Any], context: ToolContext) -> dict[str, Any]:
        """Run the function, and return MCP's `CallToolResult`. A failed call is a result too."""
        outcome = await self.run(arguments, context)
        meta = drop_none({"costUsd": context._cost_usd, "labels": list(outcome.labels) or None})
        result = build_result(outcome)
        if not meta:
            return result
        return {**result, "_meta": {**result.get("_meta", {}), **meta}}

    async def run(self, arguments: Mapping[str, Any], context: ToolContext) -> ToolOutcome:
        """Check the arguments, run `before`, then the function, and say what the call came to."""
        outcome = await self.finish(arguments, context)
        return replace(outcome, labels=tuple(context._labels))

    async def finish(self, arguments: Mapping[str, Any], context: ToolContext) -> ToolOutcome:
        try:
            given = self.arguments.validate_python(dict(arguments))
            for each in self.before:
                await call_with(each, given, context)
            return OkOutcome(value=await call_with(self.function, given, context))
        except ValidationError as error:
            return FailedOutcome(error=describe_invalid(error))
        except Denial as denial:
            return DeniedOutcome(reason=str(denial))
        except Confirmation as confirmation:
            return ConfirmOutcome(message=confirmation.message, phrase=confirmation.phrase)
        except Exception as error:
            return FailedOutcome(error=str(error) or type(error).__name__)


async def call_with(
    function: Callable[..., Any], given: Mapping[str, Any], context: ToolContext
) -> Any:
    """Call `function` with the arguments it names, and the context where it takes one."""
    hints = get_type_hints(function)
    passed: dict[str, Any] = {}
    for name in inspect.signature(function).parameters:
        if hints.get(name) is ToolContext:
            passed[name] = context
        elif name in given:
            passed[name] = given[name]
    if inspect.iscoroutinefunction(function):
        return await function(**passed)
    return await asyncio.to_thread(function, **passed)


def build_arguments(
    function: Callable[..., Any],
    tool: str,
    hints: Mapping[str, Any],
    contexts: tuple[str, ...],
    extra: Literal["forbid", "ignore"] = "forbid",
) -> TypeAdapter[dict[str, Any]]:
    """Return what checks the function's arguments. An argument with a default can be left out.

    `extra` says whether an argument that the function doesn't name fails the call or is dropped.
    """
    fields: dict[str, Any] = {}
    for name, parameter in inspect.signature(function).parameters.items():
        if name in contexts:
            continue
        if parameter.kind not in (parameter.POSITIONAL_OR_KEYWORD, parameter.KEYWORD_ONLY):
            raise TypeError(f"The tool {tool} can't take {parameter}. Name each argument.")
        hint = hints.get(name, Any)
        fields[name] = hint if parameter.default is parameter.empty else NotRequired[hint]

    make_shape: Any = TypedDict
    return TypeAdapter(with_config(ConfigDict(extra=extra))(make_shape(tool, fields)))


def build_result(outcome: ToolOutcome) -> dict[str, Any]:
    match outcome:
        case OkOutcome(value=value):
            return build_answer(value)
        case DeniedOutcome(reason=reason):
            return build_failure(reason)
        case FailedOutcome(error=error):
            return build_failure(error)
        case ConfirmOutcome(message=message, phrase=phrase):
            meta = drop_none({"confirmation": message, "phrase": phrase})
            return {**build_failure(message), "_meta": meta}


def build_answer(value: object) -> dict[str, Any]:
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

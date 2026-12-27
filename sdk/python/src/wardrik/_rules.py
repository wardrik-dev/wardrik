"""App rules: functions in this process that decide tool calls before they run."""

from __future__ import annotations

import asyncio
import inspect
from collections.abc import Awaitable, Callable, Mapping
from typing import Any, cast

from . import types

Decide = Callable[[types.CallDecide], types.CallDecision | Awaitable[types.CallDecision]]


class Rules:
    """The app rules this process answers, by name."""

    def __init__(self) -> None:
        self._rules: dict[str, Decide] = {}

    def add(self, name: str, decide: Decide) -> None:
        self._rules[name] = decide

    def names(self) -> list[str]:
        return list(self._rules)

    async def decide(self, call: Mapping[str, Any]) -> types.CallDecision:
        """Decide `call` with the app rule it names. Raise if this process has no such app rule."""
        name = call["app_rule"]
        decide = self._rules.get(name)
        if decide is None:
            raise LookupError(f"This process has no app rule {name}")
        given = cast(types.CallDecide, call)
        if inspect.iscoroutinefunction(decide):
            return cast(types.CallDecision, await decide(given))
        return cast(types.CallDecision, await asyncio.to_thread(decide, given))

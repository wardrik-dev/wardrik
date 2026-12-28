"""Call a tool in a test, without a server.

```python
from wardrik.testing import ConfirmOutcome, call_tool

assert call_tool(refund, order_id="A1", amount=600) == ConfirmOutcome(message="Refund $600 on A1?")
assert call_tool(refund, confirmed=True, order_id="A1", amount=600).status == "ok"
```
"""

from __future__ import annotations

import asyncio
from collections.abc import Callable, Mapping
from typing import Any

from ._tools import (
    TOOL,
    ConfirmOutcome,
    DeniedOutcome,
    FailedOutcome,
    OkOutcome,
    Tool,
    ToolContext,
    ToolOutcome,
)

__all__ = [
    "ConfirmOutcome",
    "DeniedOutcome",
    "FailedOutcome",
    "OkOutcome",
    "ToolOutcome",
    "call_tool",
    "call_tool_async",
]


def call_tool(
    function: Callable[..., Any],
    *,
    confirmed: bool = False,
    context: Mapping[str, Any] | None = None,
    **arguments: Any,
) -> ToolOutcome:
    """Call a function that `tool` decorated, and return what the call came to.

    The call takes the same steps as a call from a worker.

    The arguments are checked against the function's annotations, then `before` and the function
    run. `confirmed=True` runs the call as it runs after a person approves its `confirm`. `context`
    sets what the server would set on the call: `id`, `agent`, `conversation`, `run`, `user` and
    `metadata`, and, for an app policy, `name`, the name of the call that it decides.
    """
    return asyncio.run(call_tool_async(function, confirmed=confirmed, context=context, **arguments))


async def call_tool_async(
    function: Callable[..., Any],
    *,
    confirmed: bool = False,
    context: Mapping[str, Any] | None = None,
    **arguments: Any,
) -> ToolOutcome:
    """From async code, call a function that `tool` decorated. Sync code uses `call_tool`."""
    tool: Tool | None = getattr(function, TOOL, None)
    if tool is None:
        raise TypeError(f"{function.__name__} isn't a tool. Decorate it with tool first.")
    fields = {"id": "call_test", **(context or {})}
    built = ToolContext(
        agent=fields.get("agent"),
        run=fields.get("run"),
        idempotency_key=fields["id"],
        id=fields["id"],
        name=fields.get("name", tool.name),
        conversation=fields.get("conversation"),
        user=fields.get("user"),
        metadata=dict(fields.get("metadata") or {}),
        confirmed=confirmed,
    )
    return await tool.run(arguments, built)

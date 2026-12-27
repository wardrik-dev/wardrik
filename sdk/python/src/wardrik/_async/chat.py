"""Follows a run for the AI SDK's `useChat`."""

from __future__ import annotations

import logging
from collections.abc import AsyncGenerator, Mapping, Sequence
from contextlib import aclosing
from typing import TYPE_CHECKING, Any

from .._chat import (
    DONE,
    ENDS,
    ChunkWriter,
    Decision,
    OnError,
    encode_chunk,
    read_decisions,
    read_last,
    read_question,
)
from .._reply import read_run
from ..types import WardrikEvent

if TYPE_CHECKING:
    from .agent import AsyncAgent

logger = logging.getLogger("wardrik")


def follow_chat(
    agent: AsyncAgent, messages: Sequence[Mapping[str, Any]]
) -> AsyncGenerator[WardrikEvent, None]:
    """Send the last message, or its decisions, and return the events of the run that follows."""
    last = read_last(messages)
    if last["role"] == "user":
        return agent.stream(id=last["id"], content=read_question(last))
    return resume_run(agent, read_decisions(last))


async def resume_run(
    agent: AsyncAgent, decisions: list[Decision]
) -> AsyncGenerator[WardrikEvent, None]:
    snapshot = await agent.read()
    for decision in decisions:
        await send_decision(agent, decision)

    run: str | None = None
    async with agent.stream_events(after=snapshot["cursor"]) as events:
        async for event in events:
            if run is None and event["type"] == "wardrik.run.resumed":
                run = read_run(event)
            if run is not None and read_run(event) == run:
                yield event


async def send_decision(agent: AsyncAgent, decision: Decision) -> None:
    if decision.approved and decision.reason is not None:
        await agent.approve(decision.id, note=decision.reason)
    elif decision.approved:
        await agent.approve(decision.id)
    elif decision.reason is not None:
        await agent.deny(decision.id, reason=decision.reason)
    else:
        await agent.deny(decision.id)


async def write_chat(
    events: AsyncGenerator[WardrikEvent, None], on_error: OnError
) -> AsyncGenerator[str, None]:
    """Yield the events as server-sent events, until the run ends or waits for a person.

    The response has started by the time that anything fails, so a failure is a chunk too.
    """
    writer = ChunkWriter()
    try:
        async with aclosing(events) as following:
            async for event in following:
                for chunk in writer.write(event):
                    yield encode_chunk(chunk)
                if event["type"] in ENDS:
                    break
    except Exception as error:
        logger.warning("A chat stream failed.", exc_info=error)
        yield encode_chunk({"type": "error", "errorText": on_error(error)})
    yield DONE

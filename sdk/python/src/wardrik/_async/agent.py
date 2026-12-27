"""One agent."""

from __future__ import annotations

import uuid
from collections.abc import AsyncGenerator, Mapping, Sequence
from contextlib import aclosing
from typing import Any, Unpack

from .._chat import OnError, UIMessage, read_messages
from .._reply import (
    Reply,
    creates_message,
    ends_run,
    read_reply,
    read_run,
    read_text,
    starts_run,
)
from ..types import Ask, WardrikEvent
from .chat import follow_chat, write_chat
from .operations import AsyncAgentOperations


class AsyncAgent(AsyncAgentOperations):
    """An agent, or one of its conversations. `AsyncWardrik.agent` returns one.

    - Most methods make one request, to the `agent.*` operation of the same name.
    - `stream` and `reply` also follow the run that answers a message.
    - A method that can act on a conversation acts on `conversation`.
    """

    async def stream(self, **message: Unpack[Ask]) -> AsyncGenerator[WardrikEvent, None]:
        """Send a message, and yield the events of the run that answers it until the run ends.

            async for event in agent.stream(content="What's on fire?"):
                if event["type"] == "wardrik.message.delta":
                    print(event["data"]["delta"], end="")

        - `stream` takes what `ask` takes. It sends the message when you start to iterate.
        - `id` defaults to a random UUID. If you send a message again with the same ID, the agent
          answers it once.
        - If the run waits for a person, approve or deny each interrupt. The run then continues on
          the same stream.
        """
        id = message.setdefault("id", str(uuid.uuid4()))
        asked = await self.ask(**message)
        after = asked["cursor"]
        run: str | None = None

        async with self.stream_events(after=after) as events:
            async for event in events:
                if starts_run(event, id):
                    run = read_run(event)
                if run is None:
                    if creates_message(event, id):
                        yield event
                    continue
                if read_run(event) == run or event["type"] == "wardrik.agent.started":
                    yield event
                    if ends_run(event):
                        return

    async def reply(self, **message: Unpack[Ask]) -> Reply:
        """Send a message, and return when the run that answers it ends or waits for a person.

            reply = await agent.reply(content="What's on fire?")
            if reply.status == "completed":
                print(reply.text)

        `reply` takes what `ask` takes.
        """
        id = message.setdefault("id", str(uuid.uuid4()))
        text = ""
        async with aclosing(self.stream(**message)) as events:
            async for event in events:
                text = read_text(event, text)
                if reply := read_reply(event, id, text):
                    return reply
        raise RuntimeError("The stream ended before the run did.")

    def _stream_ui_messages(
        self, messages: Sequence[Mapping[str, Any]], on_error: OnError
    ) -> AsyncGenerator[str, None]:
        return write_chat(follow_chat(self, messages), on_error)

    async def _load_ui_messages(self) -> list[UIMessage]:
        return read_messages(await self.timeline())

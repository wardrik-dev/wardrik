"""One agent."""

from __future__ import annotations

import uuid
from collections.abc import AsyncGenerator, Mapping, Sequence
from contextlib import aclosing
from typing import Any, Unpack

from .. import types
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
from .._timeline import TIMELINE_LIMIT, TimelinePageParams
from ..types import Ask, WardrikEvent
from .chat import follow_chat, write_chat
from .events import AsyncChangeStream
from .operations import AsyncAgentOperations


class AsyncAgent(AsyncAgentOperations):
    """An agent, or one of its conversations. `AsyncWardrik.agent` returns one.

    - Most methods make one request, to the `agent.*` operation of the same name.
    - `stream` and `reply` also follow the run that answers a message.
    - A method that can act on a conversation acts on `conversation`.
    - `timeline`, `stream_timeline` and `each_timeline_page` read a conversation one page at a time.
    """

    async def timeline(self, **input: Unpack[types.AgentTimelineParams]) -> types.Timeline:
        """Read one page of the conversation: the newest 20 items, oldest first.

            page = await agent.timeline()
            if page["more"]:
                older = await agent.timeline(before=page["items"][0]["id"])

        - `limit` sets how many items the page holds.
        - `more` is true when the conversation has older items. To read the page before, pass the
          ID of the page's first item as `before`.
        - To read every page, use `each_timeline_page`.
        """
        input["limit"] = input.get("limit") or TIMELINE_LIMIT
        return await super().timeline(**input)

    def stream_timeline(
        self, **input: Unpack[types.AgentTimelineStreamParams]
    ) -> AsyncChangeStream[types.TimelineChange]:
        """Like `timeline`, but follow each change as it happens.

        The first change is the newest page, with 20 items unless `limit` sets how many. Each
        change after it holds the items that changed.
        """
        input["limit"] = input.get("limit") or TIMELINE_LIMIT
        return super().stream_timeline(**input)

    async def each_timeline_page(
        self, **input: Unpack[TimelinePageParams]
    ) -> AsyncGenerator[types.Timeline, None]:
        """Yield each page of the conversation, newest page first, until the oldest.

            pages = [page async for page in agent.each_timeline_page(limit=100)]
            items = [item for page in reversed(pages) for item in page["items"]]

        - Each page holds 20 items, oldest first, unless `limit` sets how many.
        - `before` starts from the page before the item with this ID, instead of the newest page.
        - It reads the next page only when the loop asks for it, so a loop that stops early reads
          no more pages.
        """
        page = await self.timeline(**input)
        yield page
        while page["more"]:
            input["before"] = page["items"][0]["id"]
            page = await self.timeline(**input)
            yield page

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

    async def _load_ui_messages(self, input: TimelinePageParams) -> list[UIMessage]:
        return read_messages(await self.timeline(**input))

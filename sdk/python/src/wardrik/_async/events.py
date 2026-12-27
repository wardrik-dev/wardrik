"""Streams that follow a log or a value, and reconnect after a drop."""

from __future__ import annotations

import asyncio
import json
from collections.abc import AsyncGenerator, Awaitable, Callable
from types import TracebackType
from typing import Generic, Self, TypeVar

import httpx2

from .._error import WardrikError
from .._request import Request
from .._sse import Decoder, Message
from ..types import WardrikEvent
from .http import AsyncHttp

T = TypeVar("T")

FIRST_DELAY = 0.25
LAST_DELAY = 10.0


class AsyncChangeStream(Generic[T]):
    """A value each time it changes. The `stream_*` methods return one.

    - The stream reconnects after a drop. Each connection starts again with the value as it is.
    - The stream raises a `WardrikError` for a status below 500.
    - The stream never ends by itself. Use `async with` to close its connection when you leave it.
    """

    def __init__(self, http: AsyncHttp, request: Request) -> None:
        self._http = http
        self._request = request
        self._values = self._follow()

    def __aiter__(self) -> Self:
        return self

    async def __anext__(self) -> T:
        return await self._values.__anext__()

    async def __aenter__(self) -> Self:
        return self

    async def __aexit__(
        self,
        exc_type: type[BaseException] | None,
        exc: BaseException | None,
        traceback: TracebackType | None,
    ) -> None:
        await self.aclose()

    async def aclose(self) -> None:
        """Close the connection and end the stream."""
        await self._values.aclose()

    async def _follow(self) -> AsyncGenerator[T, None]:
        await self._start()
        delay = FIRST_DELAY
        while True:
            try:
                async with self._http.open_stream(self._request, self._headers()) as response:
                    decoder = Decoder()
                    async for chunk in response.aiter_bytes():
                        for message in decoder.feed(chunk):
                            delay = FIRST_DELAY
                            self._keep(message)
                            yield json.loads(message.data)
            except WardrikError as error:
                if error.status < 500:
                    raise
            except httpx2.TransportError:
                pass
            await asyncio.sleep(delay)
            delay = min(delay * 2, LAST_DELAY)

    async def _start(self) -> None:
        """Do what the first connection needs."""

    def _headers(self) -> dict[str, str]:
        return {}

    def _keep(self, message: Message) -> None:
        """Keep what the next connection needs from a message."""


class AsyncEventStream(AsyncChangeStream[WardrikEvent]):
    """Events after a cursor. The `stream_*` methods return one.

        async with agent.stream_events(after=saved) as events:
            async for event in events:
                await save(event, events.cursor)

    - The stream reconnects after a drop, and resumes after `cursor`.
    - Deltas and tool progress don't move the cursor. The server doesn't send them again after a
      reconnect.
    - A `wardrik.events.dropped` event means that events after the cursor were trimmed from the log.
    - The stream raises a `WardrikError` for a status below 500.
    - The stream never ends by itself. Use `async with` to close its connection when you leave it.
    """

    cursor: str | None
    """The cursor after the last event. Save it, and pass it as `after` to resume."""

    def __init__(
        self,
        http: AsyncHttp,
        request: Request,
        *,
        after: str | None,
        read_head: Callable[[], Awaitable[str]],
    ) -> None:
        super().__init__(http, request)
        self.cursor = after
        self._read_head = read_head

    async def _start(self) -> None:
        if self.cursor is None:
            self.cursor = await self._read_head()

    def _headers(self) -> dict[str, str]:
        return {} if self.cursor is None else {"last-event-id": self.cursor}

    def _keep(self, message: Message) -> None:
        if message.id is not None:
            self.cursor = message.id

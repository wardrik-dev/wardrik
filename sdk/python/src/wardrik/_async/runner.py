"""Runs operations by their ID."""

from __future__ import annotations

from collections.abc import AsyncIterator, Mapping
from typing import Any

from .._request import build_request
from .events import AsyncChangeStream, AsyncEventStream
from .http import AsyncHttp


class AsyncRunner:
    def __init__(self, http: AsyncHttp) -> None:
        self.http = http

    async def call(self, id: str, input: Mapping[str, Any]) -> Any:
        """Run the operation `id`, and return its answer."""
        return await self.http.call(id, build_request(id, input))

    def read_lines(self, id: str, input: Mapping[str, Any]) -> AsyncIterator[Any]:
        """Return the lines of JSON that the operation `id` answers, one by one."""
        return self.http.read_lines(id, build_request(id, input))

    def stream_events(self, id: str, input: Mapping[str, Any]) -> AsyncEventStream:
        """Follow the log that the operation `id` reads."""
        fields = dict(input)
        after = fields.pop("after", None)

        async def read_head() -> str:
            return await self._read_head(id, fields)

        return AsyncEventStream(
            self.http, build_request(id, fields), after=after, read_head=read_head
        )

    def stream_changes(self, id: str, input: Mapping[str, Any]) -> AsyncChangeStream[Any]:
        """Follow the value that the operation `id` reads."""
        return AsyncChangeStream(self.http, build_request(id, input))

    async def _read_head(self, id: str, input: Mapping[str, Any]) -> str:
        """Return the cursor at the end of the log, so a stream has a cursor from its start."""
        if id == "agent.events":
            names = ("agent", "conversation")
            snapshot = await self.call("agent.read", {name: input.get(name) for name in names})
            return str(snapshot["cursor"])
        return str(await self.call("events.head", {"agents": input["agents"]}))

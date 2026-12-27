"""Requests to one server, with one token."""

from __future__ import annotations

import asyncio
import json
from collections.abc import AsyncIterator, Mapping
from contextlib import asynccontextmanager
from typing import Any

import httpx2

from .._request import Request, Server, encode_query, read_answer, read_error, retry_after
from .._version import __version__

# The server sends a comment on a quiet stream every 15 seconds, so a longer silence is a lost
# connection.
STREAM_TIMEOUT = httpx2.Timeout(30.0, read=90.0)


class AsyncHttp:
    def __init__(
        self, client: httpx2.AsyncClient, server: Server, user: str | None, max_retries: int = 2
    ) -> None:
        self.client = client
        self.server = server
        self.user = user
        self.max_retries = max_retries
        self._headers = {
            "authorization": f"Bearer {server.token}",
            "user-agent": f"wardrik-python/{__version__}",
        }
        if user is not None:
            self._headers["wardrik-user"] = user

    async def call(self, id: str, request: Request) -> Any:
        """Send the request of the operation `id`, and return its answer.

        A `503` with a `Retry-After` of at most a minute is sent again after that many seconds, up
        to `max_retries` times.
        """
        response = await self._send(request)
        for _ in range(self.max_retries):
            seconds = retry_after(response)
            if seconds is None:
                break
            await asyncio.sleep(seconds)
            response = await self._send(request)
        if response.status_code >= 400:
            raise read_error(
                response.status_code, response.content, response.headers.get("request-id")
            )
        return read_answer(id, response.content)

    async def _send(self, request: Request) -> httpx2.Response:
        return await self.client.request(
            request.method,
            self.server.url + request.path,
            params=encode_query(request.query),
            headers=self._headers,
            json=request.body,
        )

    async def read_lines(self, id: str, request: Request) -> AsyncIterator[Any]:
        """Send the request of the operation `id`, and yield each line of JSON it answers.

        The answer's last line, `{"end": true}`, says that the answer is whole, so it isn't
        yielded. If the answer ends without it, this raises `ValueError`.
        """
        ended = False
        async with self.client.stream(
            request.method,
            self.server.url + request.path,
            params=encode_query(request.query),
            headers=self._headers,
        ) as response:
            if response.status_code >= 400:
                body = await response.aread()
                raise read_error(response.status_code, body, response.headers.get("request-id"))
            async for text in response.aiter_lines():
                if not text:
                    continue
                line = json.loads(text)
                if line == {"end": True}:
                    ended = True
                else:
                    yield line
        if not ended:
            raise ValueError(f"The answer to {id} ended before its last line.")

    @asynccontextmanager
    async def open_stream(
        self, request: Request, headers: Mapping[str, str]
    ) -> AsyncIterator[httpx2.Response]:
        """Open the server-sent events of the request."""
        async with self.client.stream(
            request.method,
            self.server.url + request.path,
            params=encode_query(request.query),
            headers={**self._headers, "accept": "text/event-stream", **headers},
            timeout=STREAM_TIMEOUT,
        ) as response:
            if response.status_code >= 400:
                body = await response.aread()
                raise read_error(response.status_code, body, response.headers.get("request-id"))
            yield response

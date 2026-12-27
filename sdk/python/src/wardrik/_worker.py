"""Answers agents' calls to this process's tools.

A worker is an MCP server that connects to Wardrik, which is the MCP client. The messages are
JSON-RPC 2.0, one to each text frame of the WebSocket at `GET /v1/workers`.
"""

from __future__ import annotations

import asyncio
import json
import random
from collections.abc import Mapping
from contextlib import suppress
from typing import Any

from websockets.asyncio.client import ClientConnection, connect
from websockets.exceptions import ConnectionClosed, InvalidHandshake, InvalidStatus

from ._request import Server, read_error
from ._tools import Tool, ToolContext
from ._version import __version__

PROTOCOL_VERSION = "2025-06-18"
METHOD_NOT_FOUND = -32601
INVALID_PARAMS = -32602

FIRST_DELAY = 0.5
LAST_DELAY = 10.0
RESET_AFTER = 30.0
KEEPALIVE = 15.0
CONNECT_TIMEOUT = 3.0
DRAINED = "drained"


def jitter(delay: float) -> float:
    """Return a random wait between 0 and `delay` seconds.

    Workers that lost their connections together then don't all connect again at the same moment.
    """
    return random.random() * delay


class Worker:
    """The tools this process offers, and the socket it offers them on."""

    def __init__(self, name: str) -> None:
        self._name = name
        self._tools: dict[str, Tool] = {}
        self._session: Session | None = None
        self._loop: asyncio.AbstractEventLoop | None = None
        self._stopped = asyncio.Event()

    def add(self, tool: Tool) -> None:
        """Add a tool, in place of any other with its name. An open socket offers it too."""
        self._tools[tool.name] = tool
        if self._session is not None:
            self._session.announce()

    def work_sync(self, server: Server) -> None:
        """Answer calls until the process stops."""
        asyncio.run(self.work_async(server))

    async def work_async(self, server: Server) -> None:
        """Answer calls until the task is cancelled or `stop` is called. Reconnect after a drop."""
        delay = FIRST_DELAY
        loop = asyncio.get_running_loop()
        self._loop = loop
        self._stopped = asyncio.Event()
        while not self._stopped.is_set():
            started = loop.time()
            try:
                await self._serve(server)
            except InvalidStatus as refused:
                response = refused.response
                if response.status_code < 500:
                    raise read_error(
                        response.status_code,
                        bytes(response.body or b""),
                        response.headers.get("request-id"),
                    ) from None
            except (OSError, ConnectionClosed, InvalidHandshake):
                pass
            if loop.time() - started > RESET_AFTER:
                delay = FIRST_DELAY
            with suppress(TimeoutError):
                await asyncio.wait_for(self._stopped.wait(), jitter(delay))
            delay = min(delay * 2, LAST_DELAY)

    def stop_sync(self, within: float) -> None:
        """Stop `work_sync` from another thread, as `stop_async` does."""
        if self._loop is not None:
            asyncio.run_coroutine_threadsafe(self.stop_async(within), self._loop).result()

    async def stop_async(self, within: float) -> None:
        """List no tools, wait up to `within` seconds for the running calls, then disconnect."""
        self._stopped.set()
        if self._session is not None:
            await self._session.drain(within)

    async def _serve(self, server: Server) -> None:
        async with connect(
            "ws" + server.url.removeprefix("http") + "/v1/workers",
            additional_headers={"authorization": f"Bearer {server.token}"},
            user_agent_header=f"wardrik-python/{__version__}",
            ping_interval=KEEPALIVE,
            ping_timeout=KEEPALIVE,
            open_timeout=CONNECT_TIMEOUT,
            max_size=None,
        ) as socket:
            session = Session(socket, self._name, self._tools)
            self._session = session
            try:
                async for frame in socket:
                    await session.receive(json.loads(frame))
            finally:
                self._session = None
                session.cancel_all()


class Session:
    """One connection, and the calls it is answering."""

    def __init__(self, socket: ClientConnection, name: str, tools: Mapping[str, Tool]) -> None:
        self._socket = socket
        self._name = name
        self._tools = tools
        self._loop = asyncio.get_running_loop()
        self._calls: dict[Any, tuple[asyncio.Task[None], ToolContext]] = {}
        self._closing = False
        self._drained = asyncio.Event()

    async def receive(self, message: Mapping[str, Any]) -> None:
        params = message.get("params") or {}
        match message.get("method"):
            case "initialize":
                await self._send_result(message["id"], self._describe())
            case "ping":
                await self._send_result(message["id"], {})
            case "tools/list":
                await self._list(message["id"])
            case "tools/call":
                await self._start_call(message["id"], params)
            case "notifications/cancelled":
                self._cancel(params.get("requestId"))
            case None if message.get("id") == DRAINED:
                self._drained.set()
            case _ if "id" in message and "method" in message:
                await self._send_error(message["id"], METHOD_NOT_FOUND, "Method not found")

    def announce(self) -> None:
        """Say that the tools changed. Any thread can call this."""
        changed = {"method": "notifications/tools/list_changed"}
        asyncio.run_coroutine_threadsafe(self._send(changed), self._loop)

    async def drain(self, within: float) -> None:
        """List no tools, and wait until the server sends no more calls, then for the running calls.

        The server answers the `ping` sent after the empty list once it has sent its last call. It
        waits `within` seconds at most in all, then closes the socket.
        """
        deadline = self._loop.time() + within
        self._drained.clear()
        self._closing = True
        await self._send({"method": "notifications/tools/list_changed"})
        with suppress(TimeoutError):
            await asyncio.wait_for(self._drained.wait(), within)
        running = [task for task, _context in self._calls.values()]
        if running:
            await asyncio.wait(running, timeout=max(deadline - self._loop.time(), 0))
        await self._socket.close()

    def cancel_all(self) -> None:
        for id in list(self._calls):
            self._cancel(id)

    def _describe(self) -> dict[str, Any]:
        return {
            "protocolVersion": PROTOCOL_VERSION,
            "capabilities": {"tools": {"listChanged": True}},
            "serverInfo": {"name": self._name, "version": __version__},
        }

    async def _list(self, id: Any) -> None:
        closing = self._closing
        listed = [] if closing else [tool.description for tool in self._tools.values()]
        await self._send_result(id, {"tools": listed})
        if closing:
            await self._send({"id": DRAINED, "method": "ping"})

    async def _start_call(self, id: Any, params: Mapping[str, Any]) -> None:
        tool = self._tools.get(params["name"])
        if tool is None:
            await self._send_error(id, INVALID_PARAMS, f"There is no tool {params['name']}")
            return
        if self._closing:
            await self._send_error(
                id, INVALID_PARAMS, "The worker is stopping, so it takes no new calls"
            )
            return

        meta = params.get("_meta") or {}
        metadata = meta.get("metadata")
        context = ToolContext(
            agent=meta.get("agent"),
            run=meta.get("run"),
            idempotency_key=meta.get("idempotencyKey"),
            id=meta.get("idempotencyKey"),
            conversation=meta.get("conversation"),
            user=meta.get("principal"),
            metadata=metadata if isinstance(metadata, dict) else {},
            confirmed=meta.get("confirmed") is True,
        )
        task = asyncio.create_task(self._answer(id, tool, params.get("arguments") or {}, context))
        self._calls[id] = (task, context)

    async def _answer(
        self, id: Any, tool: Tool, arguments: Mapping[str, Any], context: ToolContext
    ) -> None:
        try:
            await self._send_result(id, await tool.call(arguments, context))
        finally:
            self._calls.pop(id, None)

    def _cancel(self, id: Any) -> None:
        if call := self._calls.pop(id, None):
            task, context = call
            context.cancelled.set()
            task.cancel()

    async def _send_result(self, id: Any, result: Mapping[str, Any]) -> None:
        await self._send({"id": id, "result": result})

    async def _send_error(self, id: Any, code: int, message: str) -> None:
        await self._send({"id": id, "error": {"code": code, "message": message}})

    async def _send(self, message: Mapping[str, Any]) -> None:
        # The server runs a call again, or asks a person, if its socket closed before the answer.
        with suppress(ConnectionClosed):
            await self._socket.send(json.dumps({"jsonrpc": "2.0", **message}))

"""Answers agents' calls to this process's tools.

A worker is an MCP server, and Wardrik is the MCP client. The messages are JSON-RPC 2.0. A
`Session` answers each message, and two carriers bring the messages to it: `Worker.work_async`
over the WebSocket at `GET /v1/workers`, one message to each text frame, and `Handler`, an ASGI
app, one message to each signed HTTP request.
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
        self.name = name
        self.tools: dict[str, Tool] = {}
        self._connection: Connection | None = None
        self._loop: asyncio.AbstractEventLoop | None = None
        self._stopped = asyncio.Event()

    def add(self, tool: Tool) -> None:
        """Add a tool, in place of any other with its name. An open socket offers it too."""
        self.tools[tool.name] = tool
        if self._connection is not None and self._loop is not None:
            changed = {"jsonrpc": "2.0", "method": "notifications/tools/list_changed"}
            asyncio.run_coroutine_threadsafe(self._connection.send(changed), self._loop)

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
        """Stop `work_sync` from another thread by running `stop_async` on its loop."""
        if self._loop is not None:
            asyncio.run_coroutine_threadsafe(self.stop_async(within), self._loop).result()

    async def stop_async(self, within: float) -> None:
        """List no tools, wait up to `within` seconds for the running calls, then disconnect."""
        self._stopped.set()
        if self._connection is not None:
            await self._connection.drain(within)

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
            connection = Connection(socket, Session(self.name, self.tools))
            self._connection = connection
            try:
                async for frame in socket:
                    connection.receive(json.loads(frame))
            finally:
                self._connection = None
                connection.session.cancel_all()


class Connection:
    """One socket to the server, the session that answers its messages, and the answers running."""

    def __init__(self, socket: ClientConnection, session: Session) -> None:
        self.session = session
        self._socket = socket
        self._answering: set[asyncio.Task[None]] = set()
        self._drained = asyncio.Event()

    def receive(self, message: Mapping[str, Any]) -> None:
        """Answer one message from the socket in a task of its own."""
        task = asyncio.create_task(self._answer(message))
        self._answering.add(task)
        task.add_done_callback(self._answering.discard)

    async def send(self, message: Mapping[str, Any]) -> None:
        # The server runs a call again, or asks a person, if its socket closed before the answer.
        with suppress(ConnectionClosed):
            await self._socket.send(json.dumps(message))

    async def drain(self, within: float) -> None:
        """List no tools, and wait until the server sends no more calls, then for the running calls.

        The server answers the `ping` sent after the empty list once it has sent its last call. It
        waits `within` seconds at most in all, then closes the socket.
        """
        loop = asyncio.get_running_loop()
        deadline = loop.time() + within
        self._drained.clear()
        self.session.withdraw()
        await self.send({"jsonrpc": "2.0", "method": "notifications/tools/list_changed"})
        with suppress(TimeoutError):
            await asyncio.wait_for(self._drained.wait(), within)
        if self._answering:
            await asyncio.wait(self._answering, timeout=max(deadline - loop.time(), 0))
        await self._socket.close()

    async def _answer(self, message: Mapping[str, Any]) -> None:
        if message.get("id") == DRAINED and "method" not in message:
            self._drained.set()
            return
        if (reply := await self.session.handle(message)) is not None:
            await self.send(reply)
        if message.get("method") == "tools/list" and self.session.closing:
            await self.send({"jsonrpc": "2.0", "id": DRAINED, "method": "ping"})


class Session:
    """The worker's tools, and the calls that one carrier is answering."""

    def __init__(self, name: str, tools: Mapping[str, Tool]) -> None:
        self._name = name
        self._tools = tools
        self._calls: dict[Any, tuple[asyncio.Task[Any] | None, ToolContext]] = {}
        self.closing = False

    async def handle(self, message: Mapping[str, Any]) -> dict[str, Any] | None:
        """Return the answer to one JSON-RPC message, or `None` for a message that has none.

        A call runs in the task that awaits it. Cancelling the call cancels that task.
        """
        id = message.get("id")
        params = message.get("params") or {}
        match message.get("method"):
            case "initialize":
                return build_result(id, self._describe())
            case "ping":
                return build_result(id, {})
            case "tools/list":
                listed = [] if self.closing else [tool.description for tool in self._tools.values()]
                return build_result(id, {"tools": listed})
            case "tools/call":
                return await self._call(id, params)
            case "notifications/cancelled":
                self._cancel(params.get("requestId"))
                return None
            case str() if "id" in message:
                return build_error(id, METHOD_NOT_FOUND, "Method not found")
            case _:
                return None

    def withdraw(self) -> None:
        """List no tools, and refuse new calls, so the server sends its calls to other workers."""
        self.closing = True

    def cancel_all(self) -> None:
        for id in list(self._calls):
            self._cancel(id)

    def _describe(self) -> dict[str, Any]:
        return {
            "protocolVersion": PROTOCOL_VERSION,
            "capabilities": {"tools": {"listChanged": True}},
            "serverInfo": {"name": self._name, "version": __version__},
        }

    async def _call(self, id: Any, params: Mapping[str, Any]) -> dict[str, Any] | None:
        tool = self._tools.get(params["name"])
        if tool is None:
            return build_error(id, INVALID_PARAMS, f"There is no tool {params['name']}")
        if self.closing:
            return build_error(
                id, INVALID_PARAMS, "The worker is stopping, so it takes no new calls"
            )

        meta = params.get("_meta") or {}
        metadata = meta.get("metadata")
        context = ToolContext(
            agent=meta.get("agent"),
            run=meta.get("run"),
            idempotency_key=meta.get("idempotencyKey"),
            id=meta.get("idempotencyKey"),
            name=meta.get("tool", params["name"]),
            conversation=meta.get("conversation"),
            user=meta.get("principal"),
            metadata=metadata if isinstance(metadata, dict) else {},
            confirmed=meta.get("confirmed") is True,
        )
        self._calls[id] = (asyncio.current_task(), context)
        try:
            return build_result(id, await tool.call(params.get("arguments") or {}, context))
        finally:
            self._calls.pop(id, None)

    def _cancel(self, id: Any) -> None:
        if call := self._calls.pop(id, None):
            task, context = call
            context.cancelled.set()
            if task is not None:
                task.cancel()


def build_result(id: Any, result: Mapping[str, Any]) -> dict[str, Any]:
    return {"jsonrpc": "2.0", "id": id, "result": result}


def build_error(id: Any, code: int, message: str) -> dict[str, Any]:
    return {"jsonrpc": "2.0", "id": id, "error": {"code": code, "message": message}}

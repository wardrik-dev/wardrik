"""Answers agents' calls to this process's tools.

A worker is an MCP server that connects to Wardrik, which is the MCP client. The messages are
JSON-RPC 2.0, one to each text frame of the WebSocket at `GET /v1/workers`.
"""

from __future__ import annotations

import asyncio
import json
from collections.abc import Mapping
from contextlib import suppress
from typing import Any

from websockets.asyncio.client import ClientConnection, connect
from websockets.exceptions import ConnectionClosed, InvalidHandshake, InvalidStatus

from ._request import Server, read_error
from ._rules import Rules
from ._tools import Tool, ToolContext
from ._version import __version__

PROTOCOL_VERSION = "2025-06-18"
METHOD_NOT_FOUND = -32601
INVALID_PARAMS = -32602
APP_RULE_FAILED = -32000

FIRST_DELAY = 0.5
LAST_DELAY = 30.0
KEEPALIVE = 15.0


class Worker:
    """The tools this process offers, and the socket it offers them on."""

    def __init__(self, name: str) -> None:
        self._name = name
        self._tools: dict[str, Tool] = {}
        self.rules = Rules()
        self._session: Session | None = None

    def add(self, tool: Tool) -> None:
        """Add a tool, in place of any other with its name. An open socket offers it too."""
        self._tools[tool.name] = tool
        if self._session is not None:
            self._session.announce()

    def add_rule(self, name: str, decide: Any) -> None:
        """Add an app rule, in place of any other with its name. An open socket offers it too."""
        self.rules.add(name, decide)
        if self._session is not None:
            self._session.announce_rules()

    def work_sync(self, server: Server) -> None:
        """Answer calls until the process stops."""
        asyncio.run(self.work_async(server))

    async def work_async(self, server: Server) -> None:
        """Answer calls until the task is cancelled. Reconnect after a drop."""
        delay = FIRST_DELAY
        loop = asyncio.get_running_loop()
        while True:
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
            if loop.time() - started > LAST_DELAY:
                delay = FIRST_DELAY
            await asyncio.sleep(delay)
            delay = min(delay * 2, LAST_DELAY)

    async def _serve(self, server: Server) -> None:
        async with connect(
            "ws" + server.url.removeprefix("http") + "/v1/workers",
            additional_headers={"authorization": f"Bearer {server.token}"},
            user_agent_header=f"wardrik-python/{__version__}",
            ping_interval=KEEPALIVE,
            ping_timeout=KEEPALIVE,
            max_size=None,
        ) as socket:
            session = Session(socket, self._name, self._tools, self.rules)
            self._session = session
            try:
                async for frame in socket:
                    await session.receive(json.loads(frame))
            finally:
                self._session = None
                session.cancel_all()


class Session:
    """One connection, and the calls it is answering."""

    def __init__(
        self, socket: ClientConnection, name: str, tools: Mapping[str, Tool], rules: Rules
    ) -> None:
        self._socket = socket
        self._name = name
        self._tools = tools
        self._rules = rules
        self._loop = asyncio.get_running_loop()
        self._calls: dict[Any, tuple[asyncio.Task[None], ToolContext]] = {}

    async def receive(self, message: Mapping[str, Any]) -> None:
        params = message.get("params") or {}
        match message.get("method"):
            case "initialize":
                await self._send_result(message["id"], self._describe())
            case "ping":
                await self._send_result(message["id"], {})
            case "tools/list":
                listed = [tool.description for tool in self._tools.values()]
                await self._send_result(message["id"], {"tools": listed})
            case "tools/call":
                await self._start_call(message["id"], params)
            case "calls/decide":
                self._start_decision(message["id"], params)
            case "notifications/cancelled":
                self._cancel(params.get("requestId"))
            case _ if "id" in message and "method" in message:
                await self._send_error(message["id"], METHOD_NOT_FOUND, "Method not found")

    def announce(self) -> None:
        """Say that the tools changed. Any thread can call this."""
        changed = {"method": "notifications/tools/list_changed"}
        asyncio.run_coroutine_threadsafe(self._send(changed), self._loop)

    def announce_rules(self) -> None:
        """Say that the app rules changed. Any thread can call this."""
        changed = {
            "method": "notifications/app_rules/list_changed",
            "params": {"app_rules": self._rules.names()},
        }
        asyncio.run_coroutine_threadsafe(self._send(changed), self._loop)

    def cancel_all(self) -> None:
        for id in list(self._calls):
            self._cancel(id)

    def _describe(self) -> dict[str, Any]:
        return {
            "protocolVersion": PROTOCOL_VERSION,
            "capabilities": {"tools": {"listChanged": True}},
            "serverInfo": {"name": self._name, "version": __version__},
            "_meta": {"app_rules": self._rules.names()},
        }

    def _start_decision(self, id: Any, params: Mapping[str, Any]) -> None:
        task = asyncio.create_task(self._decide(id, params))
        self._calls[id] = (task, ToolContext(agent=None, run=None, idempotency_key=None))

    async def _decide(self, id: Any, params: Mapping[str, Any]) -> None:
        try:
            await self._send_result(id, await self._rules.decide(params))
        except Exception as error:
            await self._send_error(id, APP_RULE_FAILED, str(error))
        finally:
            self._calls.pop(id, None)

    async def _start_call(self, id: Any, params: Mapping[str, Any]) -> None:
        tool = self._tools.get(params["name"])
        if tool is None:
            await self._send_error(id, INVALID_PARAMS, f"There is no tool {params['name']}")
            return

        meta = params.get("_meta") or {}
        context = ToolContext(
            agent=meta.get("agent"),
            run=meta.get("run"),
            idempotency_key=meta.get("idempotencyKey"),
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

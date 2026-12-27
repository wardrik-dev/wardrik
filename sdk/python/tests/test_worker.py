"""Tools, against a stand-in for Wardrik's side of the socket: the MCP client."""

from __future__ import annotations

import asyncio
import json
import threading
from collections.abc import AsyncIterator, Awaitable, Callable
from contextlib import asynccontextmanager, suppress
from dataclasses import dataclass
from http import HTTPStatus
from typing import Annotated, Any

import pytest
from pydantic import BaseModel, Field
from websockets.asyncio.server import ServerConnection, serve
from websockets.http11 import Request, Response

from wardrik import AsyncWardrik, ToolContext, UnauthorizedError, Wardrik
from wardrik._worker import jitter


class Peer:
    def __init__(self, socket: ServerConnection) -> None:
        self.socket = socket
        self.last = 0

    async def send(self, method: str, params: dict[str, Any], **id: int) -> None:
        message = {"jsonrpc": "2.0", "method": method, "params": params, **id}
        await self.socket.send(json.dumps(message))

    async def receive(self) -> Any:
        return json.loads(await asyncio.wait_for(self.socket.recv(), 5))

    async def request(self, method: str, **params: Any) -> Any:
        self.last += 1
        await self.send(method, params, id=self.last)
        answer = await self.receive()
        assert answer["id"] == self.last
        return answer

    async def call(self, name: str, arguments: dict[str, Any], **meta: Any) -> Any:
        answer = await self.request("tools/call", name=name, arguments=arguments, _meta=meta)
        return answer["result"]

    async def list_tools(self) -> list[Any]:
        started = await self.request("initialize", protocolVersion="2025-06-18", capabilities={})
        assert started["result"]["protocolVersion"] == "2025-06-18"
        await self.send("notifications/initialized", {})
        listed: list[Any] = (await self.request("tools/list"))["result"]["tools"]
        return listed


@dataclass
class Host:
    url: str
    peers: asyncio.Queue[Peer]

    async def meet(self) -> Peer:
        return await asyncio.wait_for(self.peers.get(), 5)


@asynccontextmanager
async def host() -> AsyncIterator[Host]:
    peers: asyncio.Queue[Peer] = asyncio.Queue()

    def check(socket: ServerConnection, request: Request) -> Response | None:
        if request.headers["authorization"] == "Bearer wdk_secret":
            return None
        body = json.dumps({"error": {"type": "unauthorized", "message": "Unknown token."}})
        return socket.respond(HTTPStatus.UNAUTHORIZED, body)

    async def meet(socket: ServerConnection) -> None:
        await peers.put(Peer(socket))
        await socket.wait_closed()

    async with serve(meet, "127.0.0.1", 0, process_request=check) as server:
        port = server.sockets[0].getsockname()[1]
        yield Host(f"http://127.0.0.1:{port}", peers)


def work(
    add: Callable[[AsyncWardrik], None], talk: Callable[[Peer, AsyncWardrik], Awaitable[None]]
) -> None:
    """Run a worker with the tools that `add` adds, while `talk` acts as the server."""

    async def run() -> None:
        async with host() as server, AsyncWardrik(server.url, token="wdk_secret") as wardrik:
            add(wardrik)
            working = asyncio.create_task(wardrik.work())
            await talk(await server.meet(), wardrik)
            working.cancel()
            with suppress(asyncio.CancelledError):
                await working

    asyncio.run(run())


class Line(BaseModel):
    sku: str
    count: int = 1


def test_offers_tools_as_their_functions_say() -> None:
    def add(wardrik: AsyncWardrik) -> None:
        @wardrik.tool(idempotent=True, timeout=300, max_result_bytes=262_144)
        def refund_order(
            order_id: Annotated[str, Field(description="The order's number.")],
            context: ToolContext,
            lines: list[Line] | None = None,
        ) -> None:
            """Refund an order."""

        @wardrik.tool(
            name="look", title="Look", description="Look around.", read_only=True, open_world=True
        )
        async def peek() -> str:
            return "Nothing here."

    async def talk(peer: Peer, _wardrik: AsyncWardrik) -> None:
        refund, look = await peer.list_tools()
        assert (refund["name"], refund["description"]) == ("refund_order", "Refund an order.")
        assert refund["annotations"] == {
            "readOnlyHint": False,
            "idempotentHint": True,
            "openWorldHint": False,
        }
        assert refund["_meta"] == {"timeoutMs": 300_000, "maxResultBytes": 262_144}
        schema = refund["inputSchema"]
        assert schema["type"] == "object"
        assert schema["required"] == ["order_id"]
        assert set(schema["properties"]) == {"order_id", "lines"}
        assert schema["properties"]["order_id"]["description"] == "The order's number."

        assert (look["name"], look["title"]) == ("look", "Look")
        assert look["annotations"]["readOnlyHint"] is True
        assert look["annotations"]["openWorldHint"] is True
        assert "_meta" not in look

    work(add, talk)


def test_answers_calls() -> None:
    seen: list[ToolContext] = []

    def add(wardrik: AsyncWardrik) -> None:
        @wardrik.tool()
        def total(lines: list[Line], context: ToolContext) -> dict[str, int]:
            seen.append(context)
            context.cost(0.25)
            context.cost(0.5)
            return {"count": sum(line.count for line in lines)}

        @wardrik.tool()
        async def look() -> str:
            return "Nothing here."

        @wardrik.tool()
        def count() -> list[int]:
            return [1, 2]

        @wardrik.tool()
        def fail(context: ToolContext) -> None:
            context.cost(1)
            raise LookupError("No such order.")

    async def talk(peer: Peer, _wardrik: AsyncWardrik) -> None:
        await peer.list_tools()
        lines = [{"sku": "a", "count": 2}, {"sku": "b"}]
        assert await peer.call(
            "total", {"lines": lines}, agent="agt_1", run="r1", idempotencyKey="k1"
        ) == {
            "content": [{"type": "text", "text": '{"count":3}'}],
            "structuredContent": {"count": 3},
            "_meta": {"costUsd": 0.75},
        }
        assert (seen[0].agent, seen[0].run, seen[0].idempotency_key) == ("agt_1", "r1", "k1")
        look = await peer.call("look", {})
        assert look == {"content": [{"type": "text", "text": "Nothing here."}]}
        assert await peer.call("count", {}) == {"content": [{"type": "text", "text": "[1,2]"}]}
        assert await peer.call("fail", {}) == {
            "isError": True,
            "content": [{"type": "text", "text": "No such order."}],
            "_meta": {"costUsd": 1.0},
        }

        invalid = await peer.call("total", {"lines": [{}], "limit": 3})
        assert invalid["isError"] is True
        assert invalid["content"][0]["text"].splitlines() == [
            "lines.0.sku: Field required",
            "limit: Extra inputs are not permitted",
        ]
        missing = await peer.request("tools/call", name="gone", arguments={})
        assert missing["error"]["message"] == "There is no tool gone"
        unknown = await peer.request("prompts/list")
        assert unknown["error"]["code"] == -32601

    work(add, talk)


def test_answers_with_the_labels_a_call_put_on_its_result() -> None:
    def add(wardrik: AsyncWardrik) -> None:
        @wardrik.tool(read_only=True)
        def read_email(sender: str, context: ToolContext) -> str:
            if sender == "customer":
                context.label("outside")
            return "An email."

        @wardrik.tool()
        def fetch(context: ToolContext) -> None:
            context.label("outside")
            context.cost(0.5)
            raise LookupError("The page said no.")

    async def talk(peer: Peer, _wardrik: AsyncWardrik) -> None:
        await peer.list_tools()
        assert await peer.call("read_email", {"sender": "customer"}) == {
            "content": [{"type": "text", "text": "An email."}],
            "_meta": {"labels": ["outside"]},
        }
        assert "_meta" not in await peer.call("read_email", {"sender": "team"})
        assert await peer.call("fetch", {}) == {
            "isError": True,
            "content": [{"type": "text", "text": "The page said no."}],
            "_meta": {"costUsd": 0.5, "labels": ["outside"]},
        }

    work(add, talk)


def test_cancels_calls_the_server_stops_waiting_for() -> None:
    started = threading.Barrier(3)
    stopped: list[str] = []

    def add(wardrik: AsyncWardrik) -> None:
        @wardrik.tool()
        def block(context: ToolContext) -> None:
            started.wait(5)
            if context.cancelled.wait(5):
                stopped.append("block")

        @wardrik.tool()
        async def hang() -> None:
            await asyncio.to_thread(started.wait, 5)
            try:
                await asyncio.sleep(60)
            except asyncio.CancelledError:
                stopped.append("hang")
                raise

    async def talk(peer: Peer, _wardrik: AsyncWardrik) -> None:
        await peer.send("tools/call", {"name": "block", "arguments": {}}, id=91)
        await peer.send("tools/call", {"name": "hang", "arguments": {}}, id=92)
        await asyncio.to_thread(started.wait, 5)
        await peer.send("notifications/cancelled", {"requestId": 91})
        await peer.send("notifications/cancelled", {"requestId": 92})
        assert (await peer.request("ping"))["result"] == {}

    work(add, talk)
    assert sorted(stopped) == ["block", "hang"]


def test_offers_a_tool_added_while_it_works() -> None:
    async def talk(peer: Peer, wardrik: AsyncWardrik) -> None:
        assert await peer.list_tools() == []
        wardrik.tool(name="late")(lambda: None)
        assert (await peer.receive())["method"] == "notifications/tools/list_changed"
        assert [tool["name"] for tool in await peer.list_tools()] == ["late"]

    work(lambda _wardrik: None, talk)


def test_reconnects_after_a_drop(monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setattr("wardrik._worker.FIRST_DELAY", 0.01)

    async def run() -> None:
        async with host() as server, AsyncWardrik(server.url, token="wdk_secret") as wardrik:
            wardrik.tool(name="look")(lambda: None)
            working = asyncio.create_task(wardrik.work())
            first = await server.meet()
            await first.list_tools()
            first.socket.transport.abort()
            second = await server.meet()
            assert [tool["name"] for tool in await second.list_tools()] == ["look"]
            working.cancel()

    asyncio.run(run())


def test_reconnects_when_a_starting_server_hangs_up(monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setattr("wardrik._worker.FIRST_DELAY", 0.01)
    connections = 0
    twice = asyncio.Event()

    async def hang_up(_reader: asyncio.StreamReader, writer: asyncio.StreamWriter) -> None:
        nonlocal connections
        connections += 1
        if connections == 2:
            twice.set()
        writer.close()

    async def run() -> None:
        async with await asyncio.start_server(hang_up, "127.0.0.1", 0) as server:
            port = server.sockets[0].getsockname()[1]
            async with AsyncWardrik(f"http://127.0.0.1:{port}", token="wdk_secret") as wardrik:
                working = asyncio.create_task(wardrik.work())
                await asyncio.wait_for(twice.wait(), 5)
                assert not working.done()
                working.cancel()

    asyncio.run(run())


def test_stops_by_listing_no_tools_and_answering_its_running_calls() -> None:
    started = asyncio.Event()
    finish = asyncio.Event()

    async def run() -> None:
        async with host() as server, AsyncWardrik(server.url, token="wdk_secret") as wardrik:

            @wardrik.tool()
            async def slow() -> str:
                started.set()
                await finish.wait()
                return "Done."

            working = asyncio.create_task(wardrik.work())
            peer = await server.meet()
            await peer.list_tools()
            await peer.send("tools/call", {"name": "slow", "arguments": {}}, id=50)
            await asyncio.wait_for(started.wait(), 5)

            stopping = asyncio.create_task(wardrik.stop(timeout=5))
            assert (await peer.receive())["method"] == "notifications/tools/list_changed"
            assert await peer.list_tools() == []
            assert await peer.receive() == {"jsonrpc": "2.0", "id": "drained", "method": "ping"}

            refused = await peer.request("tools/call", name="slow", arguments={})
            assert refused["error"]["code"] == -32602
            await peer.socket.send(json.dumps({"jsonrpc": "2.0", "id": "drained", "result": {}}))
            await asyncio.sleep(0.05)
            assert not stopping.done()

            finish.set()
            assert (await peer.receive())["result"] == {
                "content": [{"type": "text", "text": "Done."}]
            }
            await asyncio.wait_for(stopping, 5)
            await asyncio.wait_for(working, 5)

    asyncio.run(run())


def test_stops_a_blocking_worker_from_another_thread() -> None:
    async def run() -> None:
        async with host() as server:
            with Wardrik(server.url, token="wdk_secret") as wardrik:
                wardrik.tool(name="look")(lambda: None)
                working = asyncio.create_task(asyncio.to_thread(wardrik.work))
                peer = await server.meet()
                await peer.list_tools()

                stopping = asyncio.create_task(asyncio.to_thread(wardrik.stop, 5))
                assert (await peer.receive())["method"] == "notifications/tools/list_changed"
                assert (await peer.request("tools/list"))["result"] == {"tools": []}
                assert (await peer.receive())["id"] == "drained"
                await peer.socket.send(
                    json.dumps({"jsonrpc": "2.0", "id": "drained", "result": {}})
                )
                await asyncio.wait_for(stopping, 5)
                await asyncio.wait_for(working, 5)

    asyncio.run(run())


def test_waits_a_random_time_up_to_the_delay_before_it_connects_again() -> None:
    waits = [jitter(4.0) for _ in range(100)]

    assert all(0 <= wait < 4.0 for wait in waits)
    assert len(set(waits)) > 90


def test_stops_when_its_token_is_refused() -> None:
    async def run() -> None:
        async with host() as server:
            with Wardrik(server.url, token="wdk_wrong") as wardrik:
                await asyncio.to_thread(wardrik.work)

    with pytest.raises(UnauthorizedError, match="Unknown token"):
        asyncio.run(run())


def test_refuses_functions_it_cant_describe() -> None:
    wardrik = Wardrik("http://localhost", token="wdk_secret")
    with pytest.raises(TypeError, match="Name each argument"):
        wardrik.tool(name="any")(lambda *args: None)


@pytest.mark.parametrize("usd", [-1, float("nan"), float("inf")])
def test_refuses_a_cost_that_isnt_an_amount(usd: float) -> None:
    with pytest.raises(ValueError, match="at least 0"):
        ToolContext(agent=None, run=None, idempotency_key=None).cost(usd)


def test_answers_a_confirmation_refuses_a_denial_and_runs_a_confirmed_call() -> None:
    refunds: list[str] = []

    def add(wardrik: AsyncWardrik) -> None:
        def refund_limits(order_id: str, amount: float, context: ToolContext) -> None:
            if amount > 5000:
                context.deny("Refunds over $5,000 aren't allowed.")
            if amount > 500:
                context.confirm(f"Refund ${amount:g} on {order_id}?")

        @wardrik.tool(before=[refund_limits])
        def refund(order_id: str, amount: float, context: ToolContext) -> str:
            refunds.append(
                f"{order_id} {context.id} {context.metadata.get('account')} {context.user}"
            )
            return "Refunded."

    async def talk(peer: Peer, _wardrik: AsyncWardrik) -> None:
        await peer.list_tools()
        arguments = {"order_id": "A1", "amount": 600}
        assert await peer.call("refund", arguments, idempotencyKey="call_1") == {
            "isError": True,
            "content": [{"type": "text", "text": "Refund $600 on A1?"}],
            "_meta": {"confirmation": "Refund $600 on A1?"},
        }
        assert refunds == []
        denied = await peer.call("refund", {"order_id": "A1", "amount": 6000}, confirmed=True)
        assert denied == {
            "isError": True,
            "content": [{"type": "text", "text": "Refunds over $5,000 aren't allowed."}],
        }
        confirmed = await peer.call(
            "refund",
            arguments,
            idempotencyKey="call_1",
            confirmed=True,
            principal="cust_42",
            conversation="C1",
            metadata={"account": "acct_7"},
        )
        assert confirmed == {"content": [{"type": "text", "text": "Refunded."}]}
        assert refunds == ["A1 call_1 acct_7 cust_42"]

    work(add, talk)

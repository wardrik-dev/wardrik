import asyncio
import base64
import hashlib
import hmac
import json
import os
import threading
import time
from collections.abc import Mapping
from typing import Any

import pytest

from wardrik import AsyncWardrik, Handler, ToolContext, Wardrik

SECRET = "whsec_" + base64.b64encode(os.urandom(24)).decode()
OLD = "whsec_" + base64.b64encode(os.urandom(24)).decode()
OTHER = "whsec_" + base64.b64encode(os.urandom(24)).decode()


def sign(body: bytes, secret: str, at: int | None = None) -> dict[str, str]:
    at = int(time.time()) if at is None else at
    key = base64.b64decode(secret.removeprefix("whsec_"))
    digest = hmac.digest(key, f"msg_1.{at}.".encode() + body, hashlib.sha256)
    signature = "v1," + base64.b64encode(digest).decode()
    return {"webhook-id": "msg_1", "webhook-timestamp": str(at), "webhook-signature": signature}


def request(
    handler: Handler, body: bytes, headers: Mapping[str, str], method: str = "POST"
) -> tuple[int, dict[str, str], bytes]:
    """Send one request to the ASGI app, and return its status, headers and body."""
    sent: list[dict[str, Any]] = []
    scope = {
        "type": "http",
        "method": method,
        "path": "/",
        "headers": [(name.encode(), value.encode()) for name, value in headers.items()],
    }
    chunks = [body[:5], body[5:]]

    async def receive() -> dict[str, Any]:
        chunk = chunks.pop(0)
        return {"type": "http.request", "body": chunk, "more_body": bool(chunks)}

    async def send(message: dict[str, Any]) -> None:
        sent.append(message)

    asyncio.run(handler(scope, receive, send))
    start, end = sent
    return (
        start["status"],
        {name.decode(): value.decode() for name, value in start["headers"]},
        end["body"],
    )


def post(
    handler: Handler, message: object, secret: str = SECRET, at: int | None = None
) -> tuple[int, Any]:
    body = json.dumps(message).encode()
    status, _headers, answer = request(handler, body, sign(body, secret, at))
    return status, json.loads(answer) if answer.startswith(b"{") else answer


def refund_limits(amount: int, context: ToolContext) -> None:
    if amount > 5_000:
        context.deny("Refunds over $5,000 aren't allowed.")
    if amount > 500:
        context.confirm(f"Refund ${amount}?")


def build(secret: str | list[str] = SECRET) -> Handler:
    wardrik = Wardrik("http://127.0.0.1:1", token="wdk_secret", name="shop")

    @wardrik.tool(idempotent=True, before=[refund_limits])
    def refund(order_id: str, amount: int, context: ToolContext) -> dict[str, Any]:
        """Refund part of an order."""
        return {
            "order_id": order_id,
            "amount": amount,
            "key": context.idempotency_key,
            "agent": context.agent,
            "user": context.user,
            "metadata": context.metadata,
            "thread": threading.current_thread() is threading.main_thread(),
        }

    return wardrik.handler(secret=secret)


def call(arguments: Mapping[str, Any], **meta: Any) -> dict[str, Any]:
    return {
        "jsonrpc": "2.0",
        "id": 7,
        "method": "tools/call",
        "params": {
            "name": "refund",
            "arguments": arguments,
            "_meta": {"idempotencyKey": "call_1", **meta},
        },
    }


def test_lists_its_tools_for_a_signed_request() -> None:
    body = json.dumps({"jsonrpc": "2.0", "id": 1, "method": "tools/list"}).encode()
    status, headers, answer = request(build(), body, sign(body, SECRET))
    assert status == 200
    assert headers["content-type"] == "application/json"
    listed = json.loads(answer)
    assert listed["id"] == 1
    assert [tool["name"] for tool in listed["result"]["tools"]] == ["refund"]


def test_runs_a_call_with_what_meta_says_in_a_thread() -> None:
    meta = {"agent": "agt_1", "principal": "cust_42", "metadata": {"plan": "pro"}}
    status, answer = post(build(), call({"order_id": "A1", "amount": 20}, **meta))
    assert status == 200
    assert answer["id"] == 7
    assert answer["result"]["structuredContent"] == {
        "order_id": "A1",
        "amount": 20,
        "key": "call_1",
        "agent": "agt_1",
        "user": "cust_42",
        "metadata": {"plan": "pro"},
        "thread": False,
    }


def test_confirms_denies_and_runs_a_confirmed_call_again() -> None:
    handler = build()
    _, confirm = post(handler, call({"order_id": "A1", "amount": 600}))
    assert confirm["result"]["isError"] is True
    assert confirm["result"]["_meta"] == {"confirmation": "Refund $600?"}

    _, confirmed = post(handler, call({"order_id": "A1", "amount": 600}, confirmed=True))
    assert confirmed["result"]["structuredContent"]["amount"] == 600

    _, denied = post(handler, call({"order_id": "A1", "amount": 9_000}))
    assert denied["result"]["content"][0]["text"] == "Refunds over $5,000 aren't allowed."


def test_answers_unknown_tools_and_methods_with_json_rpc_errors() -> None:
    handler = build()
    missing = {"jsonrpc": "2.0", "id": 2, "method": "tools/call", "params": {"name": "nope"}}
    assert post(handler, missing)[1]["error"]["code"] == -32602
    unknown = {"jsonrpc": "2.0", "id": 3, "method": "resources/list"}
    assert post(handler, unknown)[1]["error"]["code"] == -32601


def test_refuses_a_body_that_is_not_one_json_rpc_message() -> None:
    handler = build()
    status, _headers, answer = request(handler, b"{", sign(b"{", SECRET))
    assert (status, json.loads(answer)["error"]["code"]) == (400, -32700)
    status, batch = post(handler, [{"jsonrpc": "2.0", "id": 1, "method": "tools/list"}])
    assert (status, batch["error"]["code"]) == (400, -32600)


def test_accepts_a_notification_with_no_answer() -> None:
    assert post(build(), {"jsonrpc": "2.0", "method": "notifications/initialized"}) == (202, b"")


def test_refuses_a_wrong_missing_old_or_tampered_signature() -> None:
    handler = build()
    listing = {"jsonrpc": "2.0", "id": 1, "method": "tools/list"}
    assert post(handler, listing, secret=OTHER)[0] == 401
    assert post(handler, listing, at=int(time.time()) - 6 * 60)[0] == 401
    body = json.dumps(listing).encode()
    assert request(handler, body, {})[0] == 401
    assert request(handler, body, sign(body + b" ", SECRET))[0] == 401


def test_accepts_any_of_its_secrets_and_any_of_the_signatures() -> None:
    listing = {"jsonrpc": "2.0", "id": 1, "method": "tools/list"}
    assert post(build([SECRET, OLD]), listing, secret=OLD)[0] == 200

    body = json.dumps(listing).encode()
    headers = sign(body, SECRET)
    other = sign(body, OTHER)["webhook-signature"]
    headers["webhook-signature"] = f"{other} {headers['webhook-signature']}"
    assert request(build(), body, headers)[0] == 200


def test_refuses_any_method_but_post() -> None:
    status, headers, _ = request(build(), b"", {}, method="GET")
    assert (status, headers["allow"]) == (405, "POST")


def test_reads_its_secret_from_the_environment_and_needs_one(
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    wardrik = AsyncWardrik("http://127.0.0.1:1", token="wdk_secret")
    monkeypatch.setenv("WARDRIK_WORKER_SECRET", SECRET)
    handler = wardrik.handler()
    assert post(handler, {"jsonrpc": "2.0", "id": 1, "method": "tools/list"})[0] == 200
    monkeypatch.delenv("WARDRIK_WORKER_SECRET")
    with pytest.raises(ValueError):
        wardrik.handler()


def test_answers_the_lifespan_of_a_server_that_runs_it_alone() -> None:
    sent: list[dict[str, Any]] = []
    incoming = [{"type": "lifespan.startup"}, {"type": "lifespan.shutdown"}]

    async def receive() -> dict[str, Any]:
        return incoming.pop(0)

    async def send(message: dict[str, Any]) -> None:
        sent.append(message)

    asyncio.run(build()({"type": "lifespan"}, receive, send))
    assert [each["type"] for each in sent] == [
        "lifespan.startup.complete",
        "lifespan.shutdown.complete",
    ]

"""Answers agents' calls to this process's tools over signed HTTP requests."""

from __future__ import annotations

import base64
import binascii
import hashlib
import hmac
import json
import os
import time
from collections.abc import Awaitable, Callable, Mapping, Sequence
from typing import Any

from ._worker import Session, Worker

Scope = dict[str, Any]
Message = dict[str, Any]
Receive = Callable[[], Awaitable[Message]]
Send = Callable[[Message], Awaitable[None]]

TOLERANCE = 5 * 60


class Handler:
    """An ASGI app that answers each signed request from the server with the worker's tools.

    Each request carries one JSON-RPC message, signed as Standard Webhooks specifies. The handler
    answers a request that one of its secrets signed in the last five minutes, and refuses any other
    with `401`. A synchronous tool runs in a thread, so it doesn't hold up other requests.
    """

    def __init__(self, worker: Worker, secret: str | Sequence[str] | None) -> None:
        given = secret or os.environ.get("WARDRIK_WORKER_SECRET")
        secrets = [given] if isinstance(given, str) else list(given or [])
        if not secrets:
            raise ValueError(
                "A worker secret is needed: pass secret, or set WARDRIK_WORKER_SECRET."
            )
        self._worker = worker
        self._keys = [read_key(each) for each in secrets]

    async def __call__(self, scope: Scope, receive: Receive, send: Send) -> None:
        if scope["type"] == "lifespan":
            await serve_lifespan(receive, send)
            return
        if scope["method"] != "POST":
            await respond(send, 405, b"", [(b"allow", b"POST")])
            return

        body = await read_body(receive)
        headers = {
            name.decode("latin-1"): value.decode("latin-1") for name, value in scope["headers"]
        }
        problem = verify(headers, body, self._keys, time.time())
        if problem is not None:
            await respond(send, 401, problem.encode(), [(b"content-type", b"text/plain")])
            return

        message, error = read_message(body)
        if error is not None:
            refusal = {"jsonrpc": "2.0", "id": None, "error": error}
            await respond_json(send, 400, refusal)
            return

        reply = await Session(self._worker.name, self._worker.tools).handle(message)
        if reply is None:
            await respond(send, 202, b"", [])
            return
        await respond_json(send, 200, reply)


def read_key(secret: str) -> bytes:
    """Return the HMAC key of a secret. A `whsec_` secret is the base64 of its key."""
    if secret.startswith("whsec_"):
        return base64.b64decode(secret.removeprefix("whsec_"), validate=True)
    return secret.encode()


def verify(
    headers: Mapping[str, str], body: bytes, keys: Sequence[bytes], now: float
) -> str | None:
    """Check the request's Standard Webhooks signature, and return why it is refused, if it is.

    `webhook-signature` holds `v1,<base64>` for one or more keys, separated by spaces, each the
    HMAC-SHA256 of `<webhook-id>.<webhook-timestamp>.<body>`.
    """
    id = headers.get("webhook-id")
    timestamp = headers.get("webhook-timestamp")
    signatures = headers.get("webhook-signature")
    if not id or not timestamp or not signatures:
        return "The request has no webhook-id, webhook-timestamp or webhook-signature header."
    if not timestamp.isdigit() or abs(now - int(timestamp)) > TOLERANCE:
        return "The request's webhook-timestamp isn't within five minutes of now."

    signed = f"{id}.{timestamp}.".encode() + body
    sent = [read_signature(each) for each in signatures.split(" ")]
    expected = [hmac.digest(key, signed, hashlib.sha256) for key in keys]
    if any(hmac.compare_digest(want, got) for want in expected for got in sent if got):
        return None
    return (
        "The request's webhook-signature doesn't match its body with any of the worker's secrets."
    )


def read_signature(text: str) -> bytes | None:
    if not text.startswith("v1,"):
        return None
    try:
        return base64.b64decode(text.removeprefix("v1,"), validate=True)
    except binascii.Error:
        return None


def read_message(body: bytes) -> tuple[Mapping[str, Any], dict[str, Any] | None]:
    """Parse the body as one JSON-RPC message, or return the JSON-RPC error that refuses it."""
    try:
        parsed = json.loads(body)
    except ValueError:
        return {}, {"code": -32700, "message": "Parse error"}
    if not isinstance(parsed, dict) or parsed.get("jsonrpc") != "2.0":
        return {}, {"code": -32600, "message": "Invalid Request"}
    return parsed, None


async def read_body(receive: Receive) -> bytes:
    body = bytearray()
    while True:
        message = await receive()
        body += message.get("body", b"")
        if not message.get("more_body", False):
            return bytes(body)


async def serve_lifespan(receive: Receive, send: Send) -> None:
    while True:
        message = await receive()
        if message["type"] == "lifespan.startup":
            await send({"type": "lifespan.startup.complete"})
        elif message["type"] == "lifespan.shutdown":
            await send({"type": "lifespan.shutdown.complete"})
            return


async def respond_json(send: Send, status: int, message: Mapping[str, Any]) -> None:
    await respond(
        send, status, json.dumps(message).encode(), [(b"content-type", b"application/json")]
    )


async def respond(send: Send, status: int, body: bytes, headers: list[tuple[bytes, bytes]]) -> None:
    await send({"type": "http.response.start", "status": status, "headers": headers})
    await send({"type": "http.response.body", "body": body})

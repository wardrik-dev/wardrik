"""The deployment's broker endpoint, as an ASGI app: app rules and credential requests."""

from __future__ import annotations

import base64
import hashlib
import hmac
import inspect
import json
import time
from collections.abc import Awaitable, Callable, Mapping
from typing import Any

from ._rules import Rules

Credentials = Callable[[Mapping[str, Any]], Mapping[str, Any] | Awaitable[Mapping[str, Any]]]

TOLERANCE = 300
"""The oldest and newest a request's `webhook-timestamp` may be, in seconds from now."""


class Endpoint:
    """An ASGI app that answers the deployment's broker requests that `secret` signs."""

    def __init__(self, rules: Rules, secret: str, credentials: Credentials | None) -> None:
        self._rules = rules
        self._secret = secret
        self._credentials = credentials

    async def __call__(self, scope: Mapping[str, Any], receive: Any, send: Any) -> None:
        if scope["type"] != "http":
            return
        body = await read_body(receive)
        headers = {key.decode().lower(): value.decode() for key, value in scope["headers"]}
        if not verify(self._secret, headers, body):
            await respond(send, 401, {"error": "The signature doesn't match."})
            return
        status, answer = await self._answer(json.loads(body))
        await respond(send, status, answer)

    async def _answer(self, message: Mapping[str, Any]) -> tuple[int, Any]:
        kind = message.get("type")
        try:
            if kind == "decide":
                return 200, await self._rules.decide(message)
            if kind == "credential" and self._credentials is not None:
                answer = self._credentials(message)
                return 200, await answer if inspect.isawaitable(answer) else answer
        except Exception as error:
            return 500, {"error": str(error)}
        return 404, {"error": f"This endpoint doesn't answer {kind or 'untyped'} requests."}


async def read_body(receive: Any) -> bytes:
    body = b""
    while True:
        message = await receive()
        part: bytes = message.get("body", b"")
        body += part
        if not message.get("more_body"):
            return body


async def respond(send: Any, status: int, value: Any) -> None:
    body = json.dumps(value).encode()
    headers = [(b"content-type", b"application/json"), (b"content-length", str(len(body)).encode())]
    await send({"type": "http.response.start", "status": status, "headers": headers})
    await send({"type": "http.response.body", "body": body})


def verify(secret: str, headers: Mapping[str, str], body: bytes, now: float | None = None) -> bool:
    """Check a Standard Webhooks signature, as the deployment signs its broker requests."""
    id = headers.get("webhook-id")
    timestamp = headers.get("webhook-timestamp")
    signatures = headers.get("webhook-signature")
    if not id or not timestamp or not signatures or not timestamp.isdigit():
        return False
    if abs((now if now is not None else time.time()) - int(timestamp)) > TOLERANCE:
        return False
    expected = sign(secret, f"{id}.{timestamp}.".encode() + body)
    return any(
        version == "v1" and hmac.compare_digest(signature, expected)
        for version, _, signature in (given.partition(",") for given in signatures.split(" "))
    )


def sign(secret: str, content: bytes) -> str:
    key = base64.b64decode(secret[6:]) if secret.startswith("whsec_") else secret.encode()
    return base64.b64encode(hmac.new(key, content, hashlib.sha256).digest()).decode()

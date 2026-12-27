"""The broker endpoint, as the deployment calls it."""

from __future__ import annotations

import asyncio
import base64
import hashlib
import hmac
import json
import time
from typing import Any

from wardrik import Wardrik

SECRET = "whsec_" + base64.b64encode(b"a broker's secret, 32 bytes long").decode()


def signed(body: dict[str, Any], secret: str = SECRET, age: int = 0) -> tuple[list[Any], bytes]:
    text = json.dumps(body).encode()
    timestamp = str(int(time.time()) - age)
    key = base64.b64decode(secret[6:])
    mac = hmac.new(key, b"msg_1." + timestamp.encode() + b"." + text, hashlib.sha256).digest()
    headers = [
        (b"webhook-id", b"msg_1"),
        (b"webhook-timestamp", timestamp.encode()),
        (b"webhook-signature", b"v1," + base64.b64encode(mac)),
    ]
    return headers, text


def post(app: Any, body: dict[str, Any], **sign: Any) -> tuple[int, Any]:
    headers, text = signed(body, **sign)
    sent: list[dict[str, Any]] = []

    async def receive() -> dict[str, Any]:
        return {"type": "http.request", "body": text, "more_body": False}

    async def send(message: dict[str, Any]) -> None:
        sent.append(message)

    scope = {"type": "http", "method": "POST", "path": "/wardrik", "headers": headers}
    asyncio.run(app(scope, receive, send))
    return sent[0]["status"], json.loads(sent[1]["body"])


def endpoint() -> Any:
    wardrik = Wardrik("http://127.0.0.1:4747", token="wdk_secret")

    @wardrik.rule("refunds")
    def refunds(call: Any) -> Any:
        if call["call"]["arguments"]["amount"] > 10_000:
            return {"effect": "deny", "message": "Finance only."}
        return {"effect": "allow"}

    def credentials(request: Any) -> Any:
        return {"token": "ya29", "expires_in": 3600}

    return wardrik.endpoint(secret=SECRET, credentials=credentials)


DECIDE = {
    "type": "decide",
    "app_rule": "refunds",
    "call": {"id": "call_1", "name": "stripe/create_refund", "arguments": {"amount": 12_000}},
    "agent": "acme/triage",
    "labels": [],
}


def test_answers_an_app_rule_and_a_credential_request_that_the_deployment_signed() -> None:
    app = endpoint()
    assert post(app, DECIDE) == (200, {"effect": "deny", "message": "Finance only."})
    credential = {"type": "credential", "credential": "gmail", "principal": "acme/@maria"}
    assert post(app, credential) == (200, {"token": "ya29", "expires_in": 3600})


def test_refuses_a_request_that_the_secret_didnt_sign_or_signed_too_long_ago() -> None:
    other = "whsec_" + base64.b64encode(b"another secret, also 32 bytes!!").decode()
    assert post(endpoint(), DECIDE, secret=other)[0] == 401
    assert post(endpoint(), DECIDE, age=600)[0] == 401


def test_answers_500_when_an_app_rule_fails_and_404_for_what_it_doesnt_answer() -> None:
    app = endpoint()
    assert post(app, {**DECIDE, "app_rule": "payouts"}) == (
        500,
        {"error": "This process has no app rule payouts"},
    )
    assert post(app, {"type": "servers"})[0] == 404

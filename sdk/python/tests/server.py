"""A stand-in for a Wardrik server. It records each request, and gives the test's answers."""

from __future__ import annotations

import json
import threading
import uuid
from collections import defaultdict
from collections.abc import Callable
from dataclasses import dataclass
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from typing import Any
from urllib.parse import urlsplit


@dataclass
class Received:
    method: str
    path: str
    headers: dict[str, str]
    body: Any


Answer = Callable[[BaseHTTPRequestHandler], None]


class Fake:
    """Routes are used in turn, and the last one again."""

    def __init__(self) -> None:
        self.received: list[Received] = []
        self._routes: dict[str, list[Answer]] = defaultdict(list)
        fake = self

        class Handler(BaseHTTPRequestHandler):
            def answer(self) -> None:
                fake.answer(self)

            do_GET = do_POST = do_PUT = do_DELETE = answer

            def log_message(self, format: str, *args: Any) -> None:
                pass

        self._server = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
        self._server.daemon_threads = True
        self.url = f"http://127.0.0.1:{self._server.server_port}"
        threading.Thread(target=self._server.serve_forever, args=(0.01,), daemon=True).start()

    def on(self, method: str, path: str, *answers: Answer) -> None:
        self._routes[f"{method} {path}"] += answers

    def answer(self, handler: BaseHTTPRequestHandler) -> None:
        body = handler.rfile.read(int(handler.headers.get("content-length", 0)))
        headers = {name.lower(): value for name, value in handler.headers.items()}
        method = handler.command
        self.received.append(
            Received(method, handler.path, headers, json.loads(body) if body else None)
        )
        answers = self._routes[f"{method} {urlsplit(handler.path).path}"]
        if not answers:
            return reply(404, error("not_found", "No such route."))(handler)
        (answers.pop(0) if len(answers) > 1 else answers[0])(handler)

    def close(self) -> None:
        self._server.shutdown()
        self._server.server_close()


def reply(status: int, body: Any = None, headers: dict[str, str] | None = None) -> Answer:
    def write(handler: BaseHTTPRequestHandler) -> None:
        content = b"" if body is None else json.dumps(body).encode()
        handler.send_response(status)
        handler.send_header("content-type", "application/json")
        handler.send_header("content-length", str(len(content)))
        handler.send_header("request-id", "req_test")
        for name, value in (headers or {}).items():
            handler.send_header(name, value)
        handler.end_headers()
        handler.wfile.write(content)

    return write


def error(type: str, message: str) -> dict[str, Any]:
    return {"error": {"type": type, "message": message}}


def event(type: str, data: dict[str, Any], *, sequence: int = 0, run: str = "a" * 32) -> Any:
    """Return an event of the run. It's durable if it has a sequence."""
    return {
        "specversion": "1.0",
        "id": str(uuid.uuid4()),
        "source": "wardrik://test/agents/agt_1",
        "type": f"wardrik.{type}",
        "subject": f"runs/{run}",
        "time": "2026-12-26T00:00:00Z",
        "datacontenttype": "application/json",
        "traceparent": f"00-{run}-00f067aa0ba902b7-01",
        "data": data,
        **({"sequence": f"{sequence:012}"} if sequence else {}),
    }


def stream(*events: Any) -> Answer:
    """Write the events, then drop the connection."""

    def write(handler: BaseHTTPRequestHandler) -> None:
        handler.send_response(200)
        handler.send_header("content-type", "text/event-stream")
        handler.end_headers()
        handler.wfile.write(b": open\n\n")
        for each in events:
            id = f"id: {each['sequence']}\n" if "sequence" in each else ""
            data = json.dumps(each, ensure_ascii=False)
            handler.wfile.write(f"{id}data: {data}\n\n".encode())
        handler.close_connection = True

    return write


def lines(*rows: Any) -> Answer:
    """Write each row as a line of JSON, then end the answer."""

    def write(handler: BaseHTTPRequestHandler) -> None:
        content = b"".join(json.dumps(each).encode() + b"\n" for each in rows)
        handler.send_response(200)
        handler.send_header("content-type", "application/x-ndjson")
        handler.send_header("content-length", str(len(content)))
        handler.end_headers()
        handler.wfile.write(content)

    return write

"""What both clients do to make a request and read its answer."""

from __future__ import annotations

import json
from collections.abc import Mapping
from dataclasses import dataclass
from typing import Any
from urllib.parse import quote, unquote, urlsplit, urlunsplit

import httpx2

from ._error import WardrikError
from ._errors import ERRORS
from ._operations import OPERATIONS


@dataclass(frozen=True, slots=True)
class Request:
    """The request that an operation makes."""

    method: str
    path: str
    query: dict[str, Any]
    body: dict[str, Any] | None


@dataclass(frozen=True, slots=True)
class Server:
    """A server's URL without its token, and the token to send to it."""

    url: str
    token: str


def read_server(url: str, token: str | None) -> Server:
    """Take the token out of `url`. The token is the URL's password, or its name if it has none."""
    parts = urlsplit(url)
    carried = unquote(parts.password or parts.username or "")
    if carried and token:
        raise ValueError(
            "The URL and token or WARDRIK_TOKEN both carry a token. Remove one of them."
        )

    sent = carried or token
    if not sent:
        raise ValueError(
            "Wardrik needs a token. Pass token, put the token in the URL, or set WARDRIK_TOKEN."
        )

    host = parts.netloc.rpartition("@")[2]
    clean = urlunsplit((parts.scheme, host, parts.path.rstrip("/"), "", ""))
    return Server(url=clean, token=sent)


def build_request(id: str, input: Mapping[str, Any]) -> Request:
    """Return the request of the operation `id`.

    Given a conversation, the request goes to the operation's path for one.
    """
    entry = OPERATIONS[id]
    fields = dict(input)
    template, names = find_path(id, fields)

    path = template
    for name in names:
        path = path.replace(f"{{{name}}}", encode_segment(name, fields.pop(name, None)))

    query = {name: fields.pop(name) for name in entry.query if name in fields}
    if fields and not entry.body:
        raise TypeError(f"{id} doesn't take {', '.join(sorted(fields))}.")
    return Request(method=entry.method, path=path, query=query, body=fields if entry.body else None)


def find_path(id: str, fields: dict[str, Any]) -> tuple[str, tuple[str, ...]]:
    """Return the path's template and the fields it holds."""
    entry = OPERATIONS[id]
    if fields.get("conversation") is None:
        fields.pop("conversation", None)
        return entry.path, entry.path_params
    if entry.conversation is None:
        raise TypeError(f"{id} acts on an agent, not on a conversation.")
    return entry.conversation, (*entry.path_params, "conversation")


def encode_segment(name: str, value: object) -> str:
    if not isinstance(value, str) or not value:
        raise TypeError(f"{name} must be a string that isn't empty, not {value!r}.")
    return quote(value, safe="")


def encode_query(query: Mapping[str, Any]) -> httpx2.QueryParams:
    """Return the query's pairs. A list is sent as its name once for each item."""
    return httpx2.QueryParams({name: value for name, value in query.items() if value is not None})


def read_answer(id: str, body: bytes) -> Any:
    """Return the operation's answer. An answer of one property is that property."""
    if not body:
        return None
    answer = json.loads(body)
    unwrap = OPERATIONS[id].unwrap
    return answer if unwrap is None else answer[unwrap]


# The longest `Retry-After`, in seconds, that a request waits before it's sent again.
LONGEST_RETRY_AFTER = 60


def retry_after(response: httpx2.Response) -> int | None:
    """Return the seconds a `503` says to wait before sending the request again, or `None`."""
    header = response.headers.get("retry-after", "").strip()
    if response.status_code != 503 or not header.isdigit():
        return None
    seconds = int(header)
    return seconds if seconds <= LONGEST_RETRY_AFTER else None


def read_error(status: int, body: bytes, request_id: str | None) -> WardrikError:
    """Return the exception for an error answer."""
    try:
        error = json.loads(body)["error"]
        type, message = str(error["type"]), str(error["message"])
    except (ValueError, KeyError, TypeError):
        type, message = "unknown", f"The server answered with the status {status}."
    return ERRORS.get(type, WardrikError)(message, status=status, type=type, request_id=request_id)

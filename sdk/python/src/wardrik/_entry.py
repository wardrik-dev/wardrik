"""How an operation is served."""

from __future__ import annotations

from dataclasses import dataclass


@dataclass(frozen=True, slots=True)
class Entry:
    """Where an operation is served, and which part of the request carries each input field."""

    method: str
    path: str
    conversation: str | None
    """The path that acts on a conversation. `None` for an operation that can't act on one."""

    path_params: tuple[str, ...]
    query: tuple[str, ...]
    body: bool
    unwrap: str | None
    """The only property of the answer, which the caller gets in place of the answer."""

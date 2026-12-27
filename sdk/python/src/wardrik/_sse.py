"""Server-sent events."""

from __future__ import annotations

import re
from dataclasses import dataclass, field

# A carriage return that ends the buffer may be the first half of a line's end, so it waits.
LINE_END = re.compile(rb"\r\n|\n|\r(?!\Z)")


@dataclass(frozen=True, slots=True)
class Message:
    """One server-sent event: its `id`, if it had one, and its `data`."""

    id: str | None
    data: str


@dataclass(slots=True)
class Decoder:
    """Read server-sent events from the chunks of a response's body, in order.

    The lines end only where the format says. `httpx2`'s `iter_lines` also ends a line at characters
    such as U+2028, which JSON may hold as they are.
    """

    _buffer: bytes = b""
    _id: str | None = None
    _data: list[str] = field(default_factory=list)

    def feed(self, chunk: bytes) -> list[Message]:
        """Return the events that `chunk` completes."""
        *lines, self._buffer = LINE_END.split(self._buffer + chunk)
        read = [self._read_line(line.decode()) for line in lines]
        return [message for message in read if message is not None]

    def _read_line(self, line: str) -> Message | None:
        if not line:
            return self._finish()

        name, _, value = line.partition(":")
        value = value.removeprefix(" ")
        if name == "data":
            self._data.append(value)
        elif name == "id":
            self._id = value
        return None

    def _finish(self) -> Message | None:
        message = Message(id=self._id, data="\n".join(self._data)) if self._data else None
        self._id, self._data = None, []
        return message

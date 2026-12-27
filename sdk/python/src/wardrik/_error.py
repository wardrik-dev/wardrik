"""The base of the SDK's exceptions."""

from __future__ import annotations


class WardrikError(Exception):
    """The API answered with an error.

    Each error type has its own subclass, such as `NotFoundError`. An answer that isn't in the
    API's error format, such as a proxy's error page, raises this class with the type `unknown`.
    """

    status: int
    """The HTTP status."""

    type: str
    """The error type, such as `not_found` or `conflict`."""

    message: str
    """What went wrong, in words a person reads."""

    request_id: str | None
    """The response's `request-id`. Quote it when you ask for help."""

    def __init__(self, message: str, *, status: int, type: str, request_id: str | None) -> None:
        super().__init__(message)
        self.message = message
        self.status = status
        self.type = type
        self.request_id = request_id

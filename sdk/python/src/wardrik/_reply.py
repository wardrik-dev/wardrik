"""How the run that answered a message ended."""

from __future__ import annotations

from dataclasses import dataclass
from typing import Literal, TypeAlias

from .types import Interrupt, WardrikEvent


@dataclass(frozen=True, slots=True, kw_only=True)
class CompletedReply:
    """The run completed. `text` is the agent's last message."""

    message: str
    """The ID of the message that was answered."""

    run: str
    """The run's ID."""

    text: str
    status: Literal["completed"] = "completed"


@dataclass(frozen=True, slots=True, kw_only=True)
class WaitingReply:
    """The run waits for a person. Approve or deny each of the `interrupts`."""

    message: str
    """The ID of the message that was asked."""

    run: str
    """The run's ID."""

    interrupts: list[Interrupt]
    status: Literal["waiting"] = "waiting"


@dataclass(frozen=True, slots=True, kw_only=True)
class FailedReply:
    """The run failed. `error` says why."""

    message: str
    """The ID of the message that was asked."""

    run: str
    """The run's ID."""

    error: str
    status: Literal["failed"] = "failed"


@dataclass(frozen=True, slots=True, kw_only=True)
class CancelledReply:
    """Someone cancelled the run."""

    message: str
    """The ID of the message that was asked."""

    run: str
    """The run's ID."""

    status: Literal["cancelled"] = "cancelled"


Reply: TypeAlias = CompletedReply | WaitingReply | FailedReply | CancelledReply
"""What `agent.reply` returns. Check `status`, or match on the class."""


def read_run(event: WardrikEvent) -> str:
    """Return the run that an event belongs to: the trace ID of its `traceparent`."""
    return event["traceparent"].split("-")[1]


def read_reply(event: WardrikEvent, message: str, text: str) -> Reply | None:
    """Return the reply if `event` ends the run or makes it wait, or else `None`."""
    run = read_run(event)
    if event["type"] == "wardrik.run.completed":
        return CompletedReply(message=message, run=run, text=text)
    if event["type"] == "wardrik.run.interrupted":
        return WaitingReply(message=message, run=run, interrupts=event["data"]["interrupts"])
    if event["type"] == "wardrik.run.failed":
        return FailedReply(message=message, run=run, error=event["data"]["error"]["message"])
    if event["type"] == "wardrik.run.cancelled":
        return CancelledReply(message=message, run=run)
    return None


def read_text(event: WardrikEvent, text: str) -> str:
    """Return the text of the message that `event` completes, or else `text`."""
    if event["type"] != "wardrik.message.completed":
        return text
    parts = event["data"]["message"]["parts"]
    return "".join(part.get("content", "") for part in parts if part["type"] == "text")


def starts_run(event: WardrikEvent, message: str) -> bool:
    """Return whether `event` starts the run that answers `message`."""
    if event["type"] != "wardrik.run.started":
        return False
    return message in event["data"]["run"].get("message_ids", [])


def creates_message(event: WardrikEvent, message: str) -> bool:
    if event["type"] != "wardrik.message.created":
        return False
    return event["data"]["message"].get("id") == message


ENDS = {"wardrik.run.completed", "wardrik.run.failed", "wardrik.run.cancelled"}


def ends_run(event: WardrikEvent) -> bool:
    return event["type"] in ENDS

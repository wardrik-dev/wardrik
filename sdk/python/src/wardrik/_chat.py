"""An agent's events and timeline, in the forms that the AI SDK's `useChat` reads."""

from __future__ import annotations

import json
from collections.abc import Callable, Iterator, Mapping, Sequence
from dataclasses import dataclass, field
from typing import Any, Literal, TypeAlias

from typing_extensions import TypedDict

from .types import Interrupt, Timeline, TimelineItem, WardrikEvent

Chunk: TypeAlias = dict[str, Any]
Part: TypeAlias = dict[str, Any]
OnError: TypeAlias = Callable[[Exception], str]

DONE = "data: [DONE]\n\n"

ENDS = {
    "wardrik.run.completed",
    "wardrik.run.failed",
    "wardrik.run.cancelled",
    "wardrik.run.interrupted",
}


class UIMessage(TypedDict):
    """A message in `useChat`'s shape, ready to send as JSON."""

    id: str
    role: Literal["user", "assistant"]
    parts: list[dict[str, Any]]
    """The parts of the message. Each part's `type` says which other fields it has."""


@dataclass(frozen=True, slots=True)
class Decision:
    """A person's answer to one tool call that waited for approval."""

    id: str
    approved: bool
    reason: str | None


def hide_error(_error: Exception) -> str:
    return "An error occurred."


def encode_chunk(chunk: Chunk) -> str:
    return f"data: {json.dumps(chunk, ensure_ascii=False, separators=(',', ':'))}\n\n"


def read_question(message: Mapping[str, Any]) -> str:
    """Return the text of a person's message."""
    return "\n".join(part["text"] for part in message["parts"] if part["type"] == "text")


def read_decisions(message: Mapping[str, Any]) -> list[Decision]:
    """Return the person's answers from the agent's last message."""
    answered = [
        part["approval"] for part in message["parts"] if part.get("state") == "approval-responded"
    ]
    if not answered:
        raise ValueError("The agent's last message has no answered tool approvals.")
    return [Decision(each["id"], each["approved"], each.get("reason")) for each in answered]


def read_last(messages: Sequence[Mapping[str, Any]]) -> Mapping[str, Any]:
    """Return the last message. It's the person's, or the agent's."""
    if messages and messages[-1].get("role") in ("user", "assistant"):
        return messages[-1]
    raise ValueError(
        "The last message must be the person's, or the agent's with answered tool approvals."
    )


@dataclass(slots=True)
class ChunkWriter:
    """Turns the events of one run into chunks of the AI SDK's UI message stream."""

    started: bool = False
    seen: set[str] = field(default_factory=set)
    """The text and reasoning parts that the step has started."""

    open: set[str] = field(default_factory=set)
    """The text and reasoning parts that haven't ended."""

    tools: set[str] = field(default_factory=set)
    """The tool calls that the chat shows."""

    denied: set[str] = field(default_factory=set)
    """The denied calls. The server also completes each one with an error, which the chat skips."""

    def write(self, event: WardrikEvent) -> Iterator[Chunk]:
        data: Any = event["data"]
        match event["type"]:
            case "wardrik.run.started" | "wardrik.run.resumed":
                yield from self._start(data["run"]["id"])
            case "wardrik.message.started":
                yield {"type": "start-step"}
            case "wardrik.reasoning.delta":
                yield from self._write_delta("reasoning", data["message"]["id"], data["delta"])
            case "wardrik.message.delta":
                yield from self._end("reasoning", data["message"]["id"])
                yield from self._write_delta("text", data["message"]["id"], data["delta"])
            case "wardrik.message.retrying":
                yield from self._reset()
            case "wardrik.message.completed":
                yield from self._complete(data["message"])
            case "wardrik.tool_call.started":
                yield self._write_input(data["tool"])
            case "wardrik.tool_call.completed":
                yield from self._show(data["tool"])
                yield from self._finish(data)
            case "wardrik.tool_call.denied":
                yield from self._show(data["tool"])
                self.denied.add(data["tool"]["call"]["id"])
                yield write_denial(data)
            case "wardrik.prompts.suggested":
                yield {"type": "data-prompts", "data": {"prompts": data["prompts"]}}
            case "wardrik.run.interrupted":
                for interrupt in data["interrupts"]:
                    yield from self._ask(interrupt)
                yield {"type": "finish", "finishReason": "tool-calls"}
            case "wardrik.run.completed":
                yield {"type": "finish", "finishReason": "stop"}
            case "wardrik.run.failed":
                raise RuntimeError(data["error"]["message"])
            case "wardrik.run.cancelled":
                yield {"type": "abort", "reason": "The run was cancelled."}

    def _start(self, run: str) -> Iterator[Chunk]:
        if not self.started:
            self.started = True
            yield {"type": "start", "messageId": f"run-{run}"}

    def _write_delta(self, kind: str, message: str, delta: str) -> Iterator[Chunk]:
        id = f"{kind}-{message}"
        if id not in self.seen:
            yield {"type": f"{kind}-start", "id": id}
        self.seen.add(id)
        self.open.add(id)
        yield {"type": f"{kind}-delta", "id": id, "delta": delta}

    def _end(self, kind: str, message: str) -> Iterator[Chunk]:
        id = f"{kind}-{message}"
        if id in self.open:
            self.open.remove(id)
            yield {"type": f"{kind}-end", "id": id}

    def _complete(self, message: Mapping[str, Any]) -> Iterator[Chunk]:
        id = message.get("id", "")
        texts = [part.get("content", "") for part in message["parts"] if part["type"] == "text"]
        text = "".join(texts)
        if text and f"text-{id}" not in self.seen:
            yield from self._end("reasoning", id)
            yield from self._write_delta("text", id, text)
        yield from self._end("reasoning", id)
        yield from self._end("text", id)
        yield {"type": "finish-step"}

    def _reset(self) -> Iterator[Chunk]:
        self.seen.clear()
        self.open.clear()
        yield {"type": "reset-step"}

    def _show(self, tool: Mapping[str, Any]) -> Iterator[Chunk]:
        if tool["call"]["id"] not in self.tools:
            yield self._write_input(tool)

    def _finish(self, data: Mapping[str, Any]) -> Iterator[Chunk]:
        if data["tool"]["call"]["id"] not in self.denied:
            yield write_output(data)

    def _write_input(self, tool: Mapping[str, Any]) -> Chunk:
        call = tool["call"]
        self.tools.add(call["id"])
        return {
            "type": "tool-input-available",
            "toolCallId": f"tool-{call['id']}",
            "toolName": tool["name"],
            "input": or_empty(call.get("arguments")),
            "dynamic": True,
        }

    def _ask(self, interrupt: Interrupt) -> Iterator[Chunk]:
        if not is_tool_approval(interrupt):
            yield {"type": "data-interrupt", "id": interrupt["id"], "data": interrupt}
            return
        call = {"id": interrupt["tool_call_id"], "arguments": interrupt.get("arguments")}
        yield from self._show({"name": interrupt["name"], "call": call})
        yield {
            "type": "tool-approval-request",
            "approvalId": interrupt["id"],
            "toolCallId": f"tool-{call['id']}",
            "reason": interrupt["message"],
        }


def write_output(data: Mapping[str, Any]) -> Chunk:
    call = data["tool"]["call"]
    if data["status"] == "ok":
        return {
            "type": "tool-output-available",
            "toolCallId": f"tool-{call['id']}",
            "output": call.get("result"),
            "dynamic": True,
        }
    message = (data.get("error") or {}).get("message")
    return write_failure(call["id"], message or "The tool call failed.")


def write_denial(data: Mapping[str, Any]) -> Chunk:
    """A person's denial ends the call as denied. The policy's refusal is an error."""
    call = data["tool"]["call"]["id"]
    if data["decided"]["by"] == "person":
        return {"type": "tool-output-denied", "toolCallId": f"tool-{call}"}
    return write_failure(call, data["reason"])


def write_failure(call: str, text: str) -> Chunk:
    return {
        "type": "tool-output-error",
        "toolCallId": f"tool-{call}",
        "errorText": text,
        "dynamic": True,
    }


def is_tool_approval(interrupt: Interrupt) -> bool:
    return "tool_call_id" in interrupt and "name" in interrupt


def or_empty(arguments: Any) -> Any:
    return {} if arguments is None else arguments


def read_messages(timeline: Timeline) -> list[UIMessage]:
    """Return a conversation's timeline as the messages of a chat."""
    return [read_message(item) for item in timeline["items"]]


def read_message(item: TimelineItem) -> UIMessage:
    if item["kind"] == "user":
        return {"id": item["id"], "role": "user", "parts": [{"type": "text", "text": item["text"]}]}

    parts = [part for step in item["steps"] for part in read_parts(step)]
    waiting = [build_waiting(each, parts) for each in item.get("interrupts", [])]
    replaced = {part.get("toolCallId") for part in waiting} - {None}
    kept = [part for part in parts if part.get("toolCallId") not in replaced]
    return {"id": item["id"], "role": "assistant", "parts": [*kept, *waiting]}


def read_parts(step: Mapping[str, Any]) -> list[Part]:
    """Return what the chat shows of a step. It doesn't show delegates' work or decisions."""
    match step["type"]:
        case "thinking" | "text":
            kind = "reasoning" if step["type"] == "thinking" else "text"
            state = "streaming" if step["live"] else "done"
            return [{"type": kind, "text": step["text"], "state": state}]
        case "tool":
            tool = build_tool(step["id"], step["name"], step.get("arguments"))
            return [{**tool, **read_state(step)}]
    return []


def build_tool(id: str, name: str, arguments: Any) -> Part:
    return {
        "type": "dynamic-tool",
        "toolCallId": id,
        "toolName": name,
        "input": or_empty(arguments),
    }


def read_state(step: Mapping[str, Any]) -> Part:
    match step["status"]:
        case "running":
            return {"state": "input-available"}
        case "ok":
            return {"state": "output-available", "output": step.get("result")}
        case "denied":
            return {
                "state": "output-error",
                "errorText": step.get("error") or "The call was denied.",
            }
    return {"state": "output-error", "errorText": step.get("error") or "The tool call failed."}


def build_waiting(interrupt: Interrupt, parts: list[Part]) -> Part:
    """Return the part that waits for the person. It takes the place of the call's own part."""
    if not is_tool_approval(interrupt):
        return {"type": "data-interrupt", "id": interrupt["id"], "data": interrupt}

    id = f"tool-{interrupt['tool_call_id']}"
    shown = [part["input"] for part in parts if part.get("toolCallId") == id]
    arguments = shown[0] if shown else interrupt.get("arguments")
    return {
        **build_tool(id, interrupt["name"], arguments),
        "state": "approval-requested",
        "approval": {"id": interrupt["id"], "requestReason": interrupt["message"]},
    }

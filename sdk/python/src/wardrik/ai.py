"""Connects an agent to the `useChat` hook of the AI SDK, version 7.

A route in your app answers `useChat` with `stream_ui_messages`, and the page loads the
conversation's history from a route that returns `load_ui_messages`. The agent's replies, reasoning
and tool calls stream into the chat as AI SDK message parts. A tool call that waits for approval
appears in the chat, and the person approves it or denies it there.

[Chat with the AI SDK](https://docs.wardrik.tech/build/ai-sdk/) builds an app with this module, step
by step.
"""

from __future__ import annotations

from collections.abc import AsyncGenerator, Callable, Coroutine, Generator, Mapping, Sequence
from typing import Any, Unpack, overload

from ._async.agent import AsyncAgent
from ._chat import UIMessage, hide_error
from ._sync.agent import Agent
from ._timeline import TimelinePageParams

__all__ = ["HEADERS", "UIMessage", "load_ui_messages", "stream_ui_messages"]

HEADERS = {
    "content-type": "text/event-stream",
    "cache-control": "no-cache",
    "x-vercel-ai-ui-message-stream": "v1",
    "x-accel-buffering": "no",
}
"""The headers of a response whose body is `stream_ui_messages`."""


@overload
def stream_ui_messages(
    agent: AsyncAgent,
    messages: Sequence[Mapping[str, Any]],
    *,
    on_error: Callable[[Exception], str] = ...,
) -> AsyncGenerator[str, None]: ...
@overload
def stream_ui_messages(
    agent: Agent,
    messages: Sequence[Mapping[str, Any]],
    *,
    on_error: Callable[[Exception], str] = ...,
) -> Generator[str, None, None]: ...
def stream_ui_messages(
    agent: AsyncAgent | Agent,
    messages: Sequence[Mapping[str, Any]],
    *,
    on_error: Callable[[Exception], str] = hide_error,
) -> AsyncGenerator[str, None] | Generator[str, None, None]:
    """Answer a request from `useChat` with the body of a streaming response.

        @app.post("/api/chat")
        async def chat(request: Request) -> StreamingResponse:
            body = await request.json()
            agent = wardrik.agent(AGENT, conversation=body["id"])
            return StreamingResponse(stream_ui_messages(agent, body["messages"]), headers=HEADERS)

    An agent of `AsyncWardrik` gives an async generator. An agent of `Wardrik` gives a generator.

    - If the last message is from the person, the agent gets that message. The stream then follows
      the run that answers the message.
    - If the last message is from the agent, and the person has answered its approval requests, each
      tool call is approved or denied. The stream then follows the run as it continues. The model
      reads the `reason` that the person gives with an answer.

    The agent keeps the conversation's history, so only the last message is read. The stream ends
    when the run ends, or when the run waits for a person.

    A failed run, or a failed request to the server, ends the stream with an `error` chunk, and is
    logged to the `wardrik` logger. `on_error` turns the exception into the text that the browser
    gets. By default, the text is a general message that hides what went wrong.

    Raises a `ValueError` at once, before the stream starts, if the last message is from neither the
    person nor the agent, or if it is the agent's and has no answered approvals.
    """
    return agent._stream_ui_messages(messages, on_error)


@overload
def load_ui_messages(
    agent: AsyncAgent, **input: Unpack[TimelinePageParams]
) -> Coroutine[Any, Any, list[UIMessage]]: ...
@overload
def load_ui_messages(agent: Agent, **input: Unpack[TimelinePageParams]) -> list[UIMessage]: ...
def load_ui_messages(
    agent: AsyncAgent | Agent, **input: Unpack[TimelinePageParams]
) -> Coroutine[Any, Any, list[UIMessage]] | list[UIMessage]:
    """Return the newest 20 messages of the agent's conversation as messages for `useChat`.

        @app.get("/api/chat/{id}")
        async def history(id: str) -> list[UIMessage]:
            return await load_ui_messages(wardrik.agent(AGENT, conversation=id))

    Await the messages of an agent of `AsyncWardrik`. An agent of `Wardrik` returns them.

    Pass the messages to `useChat` as its `messages` option, so that a reload shows the
    conversation's history. If a tool call waits for approval, its part is in the
    `approval-requested` state, and the person can still answer it.

    - `limit` sets how many messages to load.
    - To load older messages, for example when the person scrolls up, pass the ID of the first
      message you have as `before`. If the conversation has no older messages, the list is empty.
    """
    return agent._load_ui_messages(input)

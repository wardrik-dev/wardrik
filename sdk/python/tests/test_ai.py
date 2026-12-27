import asyncio
import json
from pathlib import Path
from typing import Any

import pytest

from wardrik import AsyncWardrik, Wardrik
from wardrik.ai import load_ui_messages, stream_ui_messages

from .server import Fake, error, event, reply, stream

CASES = json.loads((Path(__file__).parents[2] / "fixtures/ai-sdk.json").read_text())
"""The cases that the TypeScript SDK passes too. Its test checks them with the AI SDK."""

PATH = "/v1/agents/agt_1/conversations/chat_1"


def name_of(case: dict[str, Any]) -> str:
    return str(case["name"])


def read_chunks(frames: list[str]) -> list[Any]:
    assert frames[-1] == "data: [DONE]\n\n"
    assert all(frame.startswith("data: ") and frame.endswith("\n\n") for frame in frames)
    return [json.loads(frame.removeprefix("data: ")) for frame in frames[:-1]]


def stream_blocking(server: Fake, messages: list[Any]) -> list[str]:
    with Wardrik(server.url, token="wdk_secret") as wardrik:
        return list(stream_ui_messages(wardrik.agent("agt_1", conversation="chat_1"), messages))


def stream_async(server: Fake, messages: list[Any]) -> list[str]:
    async def run() -> list[str]:
        async with AsyncWardrik(server.url, token="wdk_secret") as wardrik:
            agent = wardrik.agent("agt_1", conversation="chat_1")
            return [frame async for frame in stream_ui_messages(agent, messages)]

    return asyncio.run(run())


@pytest.mark.parametrize("read", [stream_blocking, stream_async])
@pytest.mark.parametrize("case", CASES["streams"], ids=name_of)
def test_use_chat_gets(server: Fake, case: dict[str, Any], read: Any) -> None:
    answer = {"message": {"id": "m1", "cursor": "c1"}, "decisions": [], "cursor": "c1"}
    for method, suffix, _body in case["requests"]:
        server.on(method, PATH + suffix, reply(200, answer))
    events = [
        event(each["type"], each["data"], sequence=each.get("sequence", 0), run=each["run"])
        for each in case["events"]
    ]
    server.on("GET", f"{PATH}/events", stream(*events))

    assert read_chunks(read(server, case["messages"])) == case["chunks"]
    asked = [[each.method, each.path.removeprefix(PATH), each.body] for each in server.received]
    assert asked[:-1] == case["requests"]
    assert server.received[-1].headers["last-event-id"] == "c1"


@pytest.mark.parametrize("case", CASES["timelines"], ids=name_of)
def test_a_page_loads(server: Fake, case: dict[str, Any]) -> None:
    server.on("GET", f"{PATH}/timeline", reply(200, case["timeline"]))

    async def load() -> Any:
        async with AsyncWardrik(server.url, token="wdk_secret") as wardrik:
            return await load_ui_messages(wardrik.agent("agt_1", conversation="chat_1"))

    with Wardrik(server.url, token="wdk_secret") as wardrik:
        messages = load_ui_messages(wardrik.agent("agt_1", conversation="chat_1"))
    assert messages == asyncio.run(load()) == case["messages"]


def test_older_messages_load_before_a_message(server: Fake, wardrik: Wardrik) -> None:
    hello = {"id": "msg-m1", "kind": "user", "text": "Hello"}
    server.on(
        "GET", f"{PATH}/timeline", reply(200, {"items": [hello], "cursor": "c", "more": False})
    )
    agent = wardrik.agent("agt_1", conversation="chat_1")
    assert load_ui_messages(agent, limit=50, before="msg-m2") == [
        {"id": "msg-m1", "role": "user", "parts": [{"type": "text", "text": "Hello"}]}
    ]
    load_ui_messages(agent)
    assert [each.path.removeprefix(PATH) for each in server.received] == [
        "/timeline?limit=50&before=msg-m2",
        "/timeline?limit=20",
    ]


def test_on_error_gives_the_text_the_browser_shows(
    server: Fake, wardrik: Wardrik, caplog: pytest.LogCaptureFixture
) -> None:
    server.on("POST", "/v1/agents/agt_1/messages", reply(403, error("forbidden", "Not yours.")))
    question = {"id": "m1", "role": "user", "parts": [{"type": "text", "text": "Hi"}]}
    agent = wardrik.agent("agt_1")

    hidden = read_chunks(list(stream_ui_messages(agent, [question])))
    shown = read_chunks(list(stream_ui_messages(agent, [question], on_error=str)))

    assert hidden == [{"type": "error", "errorText": "An error occurred."}]
    assert shown == [{"type": "error", "errorText": "Not yours."}]
    assert "Not yours." in caplog.text


@pytest.mark.parametrize(
    "messages",
    [
        [],
        [{"id": "s", "role": "system", "parts": []}],
        [{"id": "a", "role": "assistant", "parts": [{"type": "text", "text": "Hi."}]}],
    ],
)
def test_refuses_messages_with_nothing_to_send(wardrik: Wardrik, messages: list[Any]) -> None:
    with pytest.raises(ValueError, match="last message"):
        stream_ui_messages(wardrik.agent("agt_1"), messages)

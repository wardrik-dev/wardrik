import asyncio
from typing import Any

import pytest

from wardrik import (
    AsyncWardrik,
    NotFoundError,
    UnavailableError,
    Wardrik,
    WardrikError,
    new_conversation_id,
)

from .server import Fake, error, event, lines, reply, stream

AGENT = "/v1/agents/agt_1"


def snapshot(cursor: str) -> dict[str, Any]:
    return {"agent": {"id": "agt_1"}, "status": "idle", "cursor": cursor}


class TestConnect:
    @pytest.mark.parametrize("name", ["wdk_a%2Fb", ":wdk_a%2Fb", "admin:wdk_a%2Fb"])
    def test_takes_the_token_out_of_the_url(self, server: Fake, name: str) -> None:
        server.on("GET", AGENT, reply(200, snapshot("c1")))
        with Wardrik(server.url.replace("://", f"://{name}@") + "/") as wardrik:
            wardrik.agent("agt_1").read()
        assert server.received[0].headers["authorization"] == "Bearer wdk_a/b"

    def test_reads_the_environment(self, server: Fake, monkeypatch: pytest.MonkeyPatch) -> None:
        monkeypatch.setenv("WARDRIK_URL", server.url)
        monkeypatch.setenv("WARDRIK_TOKEN", "wdk_env")
        server.on("GET", AGENT, reply(200, snapshot("c1")))
        with Wardrik() as wardrik:
            wardrik.agent("agt_1").read()
        assert server.received[0].headers["authorization"] == "Bearer wdk_env"

    def test_refuses_no_token_and_two(self) -> None:
        with pytest.raises(ValueError, match="needs a token"):
            Wardrik("http://localhost")
        with pytest.raises(ValueError, match="both carry a token"):
            Wardrik("http://wdk_1@localhost", token="wdk_2")


class TestRequests:
    def test_send_an_id_as_one_segment(self, server: Fake, wardrik: Wardrik) -> None:
        server.on("GET", "/v1/agents/acme%2Ftri%3Fage", reply(200, snapshot("c3")))
        assert wardrik.agent("acme/tri?age").read()["cursor"] == "c3"

    def test_name_the_person_only_from_as_user(self, server: Fake, wardrik: Wardrik) -> None:
        server.on("GET", AGENT, reply(200, snapshot("c3")))
        wardrik.agent("agt_1").read()
        wardrik.as_user("cust_42").agent("agt_1").read()
        people = [each.headers.get("wardrik-user") for each in server.received]
        assert people == [None, "cust_42"]

    def test_export_and_erase_a_persons_data(self, server: Fake, wardrik: Wardrik) -> None:
        head = {"wardrik_personal_data": 1, "person": "shop/@cust_42"}
        secret = {"type": "secret", "name": "SHOP_KEY", "kind": "secret"}
        erasure: dict[str, Any] = {"person": "shop/@cust_42", "removed": {"agents": 1}, "kept": []}
        server.on("GET", "/v1/owners/me/data", lines(head, secret, {"end": True}))
        server.on("DELETE", "/v1/owners/me/data", reply(200, erasure))

        person = wardrik.as_user("cust_42")
        assert list(person.export_data()) == [head, secret]
        assert person.erase_data() == erasure
        assert [each.headers.get("wardrik-user") for each in server.received] == ["cust_42"] * 2

    def test_refuse_an_export_without_its_last_line(self, server: Fake, wardrik: Wardrik) -> None:
        server.on("GET", "/v1/owners/me/data", lines({"wardrik_personal_data": 1}))
        with pytest.raises(ValueError, match="ended before its last line"):
            list(wardrik.as_user("cust_42").export_data())

    def test_export_a_persons_data_without_blocking(self, server: Fake) -> None:
        head = {"wardrik_personal_data": 1}
        server.on("GET", "/v1/owners/me/data", lines(head, {"end": True}))

        async def read() -> list[Any]:
            async with AsyncWardrik(server.url, token="wdk_secret") as wardrik:
                return [line async for line in wardrik.as_user("cust_42").export_data()]

        assert asyncio.run(read()) == [head]

    def test_put_input_in_the_path_query_and_body(self, server: Fake, wardrik: Wardrik) -> None:
        server.on("GET", "/v1/agents", reply(200, {"agents": [], "next": None}))
        server.on("PUT", "/v1/owners/me/secrets/KEY", reply(204))
        server.on("GET", f"{AGENT}/runs", reply(200, {"runs": []}))

        wardrik.agents.list(agents=["agt_1", "agt_2"], limit=5)
        wardrik.secrets.put("me", "KEY", value="shh", purpose="header")
        wardrik.agent("agt_1").runs(all_conversations=True)

        assert [(each.path, each.body) for each in server.received] == [
            ("/v1/agents?agents=agt_1&agents=agt_2&limit=5", None),
            ("/v1/owners/me/secrets/KEY", {"value": "shh", "purpose": "header"}),
            (f"{AGENT}/runs?all_conversations=true", None),
        ]

    def test_go_to_the_conversation(self, server: Fake, wardrik: Wardrik) -> None:
        path = f"{AGENT}/conversations/C1%2F2/messages"
        server.on("POST", path, reply(202, {"message": {"id": "m", "cursor": "c"}}))
        thread = wardrik.agent("agt_1", conversation="C1/2")
        assert thread.ask(content="Hi") == {"id": "m", "cursor": "c"}
        assert server.received[0].path == path
        assert server.received[0].body == {"content": "Hi"}

    def test_run_any_operation(self, server: Fake, wardrik: Wardrik) -> None:
        server.on("POST", f"{AGENT}/messages", reply(202, {"message": {"id": "m", "cursor": "c"}}))
        wardrik.run("agent.ask", agent="agt_1", id="m", content="Hi")
        assert server.received[0].body == {"id": "m", "content": "Hi"}

    def test_refuse_input_no_operation_takes(self, wardrik: Wardrik) -> None:
        with pytest.raises(TypeError, match="agent must be a string"):
            wardrik.agent("").read()
        with pytest.raises(TypeError, match="doesn't take limt"):
            wardrik.run("agents.list", limt=5)
        with pytest.raises(TypeError, match="not on a conversation"):
            wardrik.run("agent.forget", agent="agt_1", conversation="C1")

    def test_new_conversation_ids(self) -> None:
        first, second = new_conversation_id(), new_conversation_id()
        assert first != second
        assert first.startswith("conv_") and len(first) == 21


class TestErrors:
    def test_raise_the_class_of_their_type(self, server: Fake, wardrik: Wardrik) -> None:
        server.on("GET", AGENT, reply(404, error("not_found", "No agent agt_1.")))
        with pytest.raises(NotFoundError, match=r"No agent agt_1\.") as caught:
            wardrik.agent("agt_1").read()
        assert (caught.value.status, caught.value.type) == (404, "not_found")
        assert caught.value.request_id == "req_test"

    def test_send_a_request_again_after_a_503_with_retry_after(
        self, server: Fake, wardrik: Wardrik
    ) -> None:
        busy = error("unavailable", "agt_1 is busy starting. Try again.")
        asked = {"message": {"id": "msg_1", "cursor": "c1"}}
        server.on(
            "POST",
            f"{AGENT}/messages",
            reply(503, busy, {"retry-after": "0"}),
            reply(200, asked),
        )
        assert wardrik.agent("agt_1").ask(content="hi", id="msg_1")["cursor"] == "c1"
        assert [each.body["id"] for each in server.received] == ["msg_1", "msg_1"]

    def test_raise_a_503_after_its_retries(self, server: Fake) -> None:
        busy = reply(503, error("unavailable", "The store is busy."), {"retry-after": "0"})
        server.on("GET", AGENT, busy)
        with (
            Wardrik(server.url, token="wdk_test", max_retries=1) as wardrik,
            pytest.raises(UnavailableError),
        ):
            wardrik.agent("agt_1").read()
        assert len(server.received) == 2

    def test_raise_a_503_without_retry_after_at_once(self, server: Fake, wardrik: Wardrik) -> None:
        server.on("GET", AGENT, reply(503, error("unavailable", "The store is busy.")))
        with pytest.raises(UnavailableError):
            wardrik.agent("agt_1").read()
        assert len(server.received) == 1

    def test_send_a_request_again_from_the_async_client(self, server: Fake) -> None:
        busy = reply(503, error("unavailable", "Starting."), {"retry-after": "0"})
        server.on("GET", AGENT, busy, reply(200, snapshot("c1")))

        async def read() -> str:
            async with AsyncWardrik(server.url, token="wdk_test") as wardrik:
                return str((await wardrik.agent("agt_1").read())["cursor"])

        assert asyncio.run(read()) == "c1"
        assert len(server.received) == 2

    @pytest.mark.parametrize("body", [None, ["no"], {"error": "no"}])
    def test_read_an_answer_that_is_not_the_apis(
        self, server: Fake, wardrik: Wardrik, body: Any
    ) -> None:
        server.on("GET", AGENT, reply(502, body))
        with pytest.raises(WardrikError, match="502") as caught:
            wardrik.agent("agt_1").read()
        assert caught.value.type == "unknown"


class TestStreams:
    def test_resume_after_the_cursor(
        self, server: Fake, wardrik: Wardrik, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        monkeypatch.setattr("wardrik._sync.events.FIRST_DELAY", 0.01)
        server.on("GET", AGENT, reply(200, snapshot("head")))
        server.on(
            "GET",
            f"{AGENT}/events",
            stream(event("agent.started", {"n": 1}, sequence=1), event("message.delta", {"n": 2})),
            reply(503, error("unavailable", "Starting.")),
            stream(event("agent.stopped", {"n": 3}, sequence=2)),
        )
        with wardrik.agent("agt_1").stream_events(types=["a", "b"]) as events:
            seen = [(next(events)["type"], events.cursor) for _ in range(3)]

        assert seen == [
            ("wardrik.agent.started", "000000000001"),
            ("wardrik.message.delta", "000000000001"),
            ("wardrik.agent.stopped", "000000000002"),
        ]
        streamed = [each for each in server.received if "/events" in each.path]
        assert {each.path for each in streamed} == {f"{AGENT}/events?types=a&types=b"}
        assert [each.headers["last-event-id"] for each in streamed] == [
            "head",
            "000000000001",
            "000000000001",
        ]

    def test_raise_a_refusal(self, server: Fake, wardrik: Wardrik) -> None:
        with (
            pytest.raises(NotFoundError),
            wardrik.agent("agt_1").stream_events(after="c") as events,
        ):
            next(events)

    def test_read_the_newest_20_items_unless_limit_says(
        self, server: Fake, wardrik: Wardrik
    ) -> None:
        server.on("GET", f"{AGENT}/timeline", reply(200, page([2], more=True)))
        agent = wardrik.agent("agt_1")
        assert agent.timeline()["more"] is True
        agent.timeline(limit=5, before="msg-m9")
        assert [each.path for each in server.received] == [
            f"{AGENT}/timeline?limit=20",
            f"{AGENT}/timeline?limit=5&before=msg-m9",
        ]

    def test_read_every_page_newest_first(self, server: Fake, wardrik: Wardrik) -> None:
        server.on(
            "GET",
            f"{AGENT}/timeline",
            reply(200, page([5, 6], more=True)),
            reply(200, page([3, 4], more=True)),
            reply(200, page([2], more=False)),
        )
        pages = list(wardrik.agent("agt_1").each_timeline_page(limit=2))
        assert [[item["id"] for item in each["items"]] for each in pages] == [
            ["msg-m5", "msg-m6"],
            ["msg-m3", "msg-m4"],
            ["msg-m2"],
        ]
        assert [each.path for each in server.received] == [
            f"{AGENT}/timeline?limit=2",
            f"{AGENT}/timeline?limit=2&before=msg-m5",
            f"{AGENT}/timeline?limit=2&before=msg-m3",
        ]

    def test_read_every_page_of_an_async_agent(self, server: Fake) -> None:
        server.on(
            "GET",
            f"{AGENT}/timeline",
            reply(200, page([3], more=True)),
            reply(200, page([2], more=False)),
        )

        async def run() -> list[Any]:
            async with AsyncWardrik(server.url, token="wdk_secret") as wardrik:
                return [each async for each in wardrik.agent("agt_1").each_timeline_page()]

        assert len(asyncio.run(run())) == 2
        assert [each.path for each in server.received] == [
            f"{AGENT}/timeline?limit=20",
            f"{AGENT}/timeline?limit=20&before=msg-m3",
        ]

    def test_read_no_page_after_the_loop_stops(self, server: Fake, wardrik: Wardrik) -> None:
        server.on("GET", f"{AGENT}/timeline", reply(200, page([5], more=True)))
        for _ in wardrik.agent("agt_1").each_timeline_page():
            break
        assert [each.path for each in server.received] == [f"{AGENT}/timeline?limit=20"]

    def test_follow_from_a_newest_page_of_20(self, server: Fake, wardrik: Wardrik) -> None:
        server.on("GET", f"{AGENT}/timeline", stream({"items": [], "more": False}))
        with wardrik.agent("agt_1").stream_timeline() as changes:
            assert next(changes) == {"items": [], "more": False}
        assert server.received[0].path == f"{AGENT}/timeline?limit=20"

    def test_follow_a_timeline(self, server: Fake, wardrik: Wardrik) -> None:
        server.on("GET", f"{AGENT}/timeline", stream({"items": [], "more": False}))
        with wardrik.agent("agt_1").stream_timeline(limit=3) as changes:
            assert next(changes) == {"items": [], "more": False}


RUN = "b" * 32


def page(numbers: list[int], *, more: bool) -> dict[str, Any]:
    """A page of a timeline, with a message for each number."""
    items = [{"id": f"msg-m{n}", "kind": "user", "text": f"Message {n}"} for n in numbers]
    return {"items": items, "cursor": "c9", "more": more}


def answer(server: Fake, *ending: Any) -> None:
    """Serve a run that answers the message `m`, among another run's events."""
    server.on("POST", f"{AGENT}/messages", reply(202, {"message": {"id": "m", "cursor": "c"}}))
    message = {"id": "x", "parts": [{"type": "text", "content": "Line\u2028two"}]}
    server.on(
        "GET",
        f"{AGENT}/events",
        stream(
            event("run.completed", {"run": {"id": "a" * 32}}, sequence=1),
            event("message.created", {"message": {"id": "m"}}, sequence=2),
            event("run.started", {"run": {"id": RUN, "message_ids": ["m"]}}, sequence=3, run=RUN),
            event("message.delta", {"delta": "other"}),
            event("message.delta", {"delta": "Line"}, run=RUN),
            event("message.completed", {"message": message}, sequence=4, run=RUN),
            *ending,
        ),
    )


COMPLETED = event("run.completed", {"run": {"id": RUN}}, sequence=5, run=RUN)


class TestAgent:
    def test_stream_yields_only_its_run(self, server: Fake, wardrik: Wardrik) -> None:
        answer(server, COMPLETED, event("run.started", {"run": {"id": "z"}}, sequence=6))
        events = list(wardrik.agent("agt_1").stream(content="Hi", id="m"))
        assert [each["type"].removeprefix("wardrik.") for each in events] == [
            "message.created",
            "run.started",
            "message.delta",
            "message.completed",
            "run.completed",
        ]
        assert server.received[0].body == {"content": "Hi", "id": "m"}

    def test_reply_completes(self, server: Fake, wardrik: Wardrik) -> None:
        answer(server, COMPLETED)
        given = wardrik.agent("agt_1").reply(content="Hi", id="m")
        assert given.status == "completed"
        assert (given.text, given.run, given.message) == ("Line\u2028two", RUN, "m")

    def test_reply_waits(self, server: Fake, wardrik: Wardrik) -> None:
        interrupts = [{"id": "toolu_1", "reason": "tool_approval", "message": "Refund?"}]
        waiting = {"run": {"id": RUN}, "interrupts": interrupts}
        answer(server, event("run.interrupted", waiting, sequence=5, run=RUN))
        given = wardrik.agent("agt_1").reply(content="Hi", id="m")
        assert given.status == "waiting"
        assert given.interrupts == interrupts

    def test_reply_fails(self, server: Fake, wardrik: Wardrik) -> None:
        failed = {"run": {"id": RUN}, "error": {"type": "model", "message": "No credit."}}
        answer(server, event("run.failed", failed, sequence=5, run=RUN))
        given = wardrik.agent("agt_1").reply(content="Hi", id="m")
        assert given.status == "failed"
        assert given.error == "No credit."

    def test_reply_is_cancelled(self, server: Fake, wardrik: Wardrik) -> None:
        answer(server, event("run.cancelled", {"run": {"id": RUN}}, sequence=5, run=RUN))
        assert wardrik.agent("agt_1").reply(content="Hi", id="m").status == "cancelled"


def test_the_async_client(server: Fake) -> None:
    answer(server, COMPLETED)

    async def ask() -> tuple[str, int]:
        async with AsyncWardrik(server.url, token="wdk_secret") as wardrik:
            agent = wardrik.agent("agt_1")
            given = await agent.reply(content="Hi", id="m")
            events = [each async for each in agent.stream(content="Hi", id="m")]
            assert given.status == "completed"
            return given.text, len(events)

    assert asyncio.run(ask()) == ("Line\u2028two", 5)

"""The client."""

from __future__ import annotations

import os
from collections.abc import AsyncIterator, Callable, Sequence
from types import TracebackType
from typing import Any, Self

import httpx2

from .. import types
from .._handler import Handler
from .._request import read_server
from .._tools import TOOL, Function, Tool
from .._worker import Worker
from .agent import AsyncAgent
from .http import AsyncHttp
from .operations import AsyncOperations
from .runner import AsyncRunner


class AsyncWardrik(AsyncOperations):
    """A client for one Wardrik server.

        async with AsyncWardrik() as wardrik:
            reply = await wardrik.agent("agt_support").reply(content="What's on fire?")

    - `url` defaults to `WARDRIK_URL`, then `http://127.0.0.1:4747`. The URL can carry the
      token, such as `https://wdk_...@agents.example.com`.
    - `token` defaults to the token in the URL, then `WARDRIK_TOKEN`.
    - `user` is the person an app token acts for, by their ID in your app. Leave it out for any
      other token.
    - `name` is this process's name as a tool worker.
    - `timeout` is the number of seconds that a request may take.
    - `max_retries` is how many times a request is sent again after the server answers `503` with
      a `Retry-After` header, waiting the seconds it names.
    - `http_client` sends the requests, with its own timeout in place of `timeout`.

    Raises a `ValueError` without a token, or with a token in both the URL and `token` or
    `WARDRIK_TOKEN`.
    """

    def __init__(
        self,
        url: str | None = None,
        *,
        token: str | None = None,
        user: str | None = None,
        name: str = "wardrik-sdk",
        timeout: float = 60.0,
        max_retries: int = 2,
        http_client: httpx2.AsyncClient | None = None,
    ) -> None:
        server = read_server(
            url or os.environ.get("WARDRIK_URL") or "http://127.0.0.1:4747",
            token or os.environ.get("WARDRIK_TOKEN"),
        )
        client = http_client or httpx2.AsyncClient(timeout=timeout)
        self._http = AsyncHttp(client, server, user, max_retries)
        self._name = name
        self._worker = Worker(name)
        super().__init__(AsyncRunner(self._http))

    async def __aenter__(self) -> Self:
        return self

    async def __aexit__(
        self,
        exc_type: type[BaseException] | None,
        exc: BaseException | None,
        traceback: TracebackType | None,
    ) -> None:
        await self.aclose()

    async def aclose(self) -> None:
        """Close the client's connections, which the clients from `as_user` share."""
        await self._http.client.aclose()

    def as_user(self, user: str) -> AsyncWardrik:
        """Return a client that acts for the person `user`, with an app token. Makes no request.

            agent = wardrik.as_user(session.user_id).agent(agent_id)

        An app token acts for the people of its org. Each request names one of them by their ID in
        your app, and reaches only what that person owns: their agents, secrets and connections. An
        operation that takes an owner takes `"me"` for the person.
        """
        server = self._http.server
        return AsyncWardrik(
            server.url,
            token=server.token,
            user=user,
            name=self._name,
            max_retries=self._http.max_retries,
            http_client=self._http.client,
        )

    def export_data(self) -> AsyncIterator[types.PersonalDataLine]:
        """Yield what the deployment holds about the person this client acts for, line by line.

            async for line in wardrik.as_user(session.user_id).export_data():
                lines.append(line)

        The first line names the person, and each line after it has a `type`, such as
        `conversation` or `secret`. A secret's line has its name and kind, never its value. If the
        export ends before its last line, iterating raises `ValueError`, so a loop that finishes
        has read the whole export.
        """
        return self.person.export("me")

    async def erase_data(self) -> types.Erasure:
        """Delete everything the deployment holds about the person this client acts for.

            erasure = await wardrik.as_user(session.user_id).erase_data()

        It deletes their tokens, agents, private conversations, secrets, saved settings, knowledge
        and workflow runs. It returns how many of each it removed, and what it kept and why.
        Calling it again removes nothing more.
        """
        return await self.person.erase("me")

    def agent(self, id: str, *, conversation: str | None = None) -> AsyncAgent:
        """Return an agent, or one of its conversations. Makes no request.

        Each conversation has its own history. Without `conversation`, the methods act on the
        agent's main conversation.
        """
        return AsyncAgent(self._runner, id, conversation)

    async def run(self, operation: str, /, **input: Any) -> Any:
        """Run any operation by its ID, with all its input as keywords.

            await wardrik.run("agent.ask", agent="agt_support", content="Hi")

        Every operation also has a method of its own, such as `agent.ask`.
        """
        return await self._runner.call(operation, input)

    def tool(
        self,
        *,
        name: str | None = None,
        title: str | None = None,
        description: str | None = None,
        read_only: bool = False,
        idempotent: bool = False,
        open_world: bool = False,
        timeout: float | None = None,
        max_result_bytes: int | None = None,
        before: Sequence[Callable[..., Any]] = (),
    ) -> Callable[[Function], Function]:
        """Offer the decorated function to agents as a tool. The function runs in this process.

            @wardrik.tool(read_only=True)
            def order_status(order_id: str) -> dict[str, str]:
                \"\"\"Return an order's status.\"\"\"
                return {"order_id": order_id, "status": "shipped"}

        Agents whose tools include `workers/*` can call the tool once `work` runs. The function's
        annotations are the schema of its arguments. The function can be `async`. Raise an exception
        to fail the call: the model reads the exception's message. A parameter annotated with
        `ToolContext` gets the call's context.

        - `name` defaults to the function's name.
        - `description` defaults to the function's docstring. The model reads it.
        - `read_only` says that the tool changes nothing. A call to any other tool waits for a
          person's approval, unless the agent's policy allows the call.
        - `idempotent` says that running the tool again with the same idempotency key has no further
          effect. If a call is interrupted, the server runs it again only if the tool is
          `idempotent` or `read_only`.
        - `open_world` says that every result holds content from strangers, such as web pages or
          email. After such a result, the agent's gated calls need a person's approval, unless the
          policy lists them under `allow_after`. A tool that returns such content only sometimes
          calls `context.label("outside")` on those results instead.
        - `timeout` is the number of seconds that the server waits for an answer. It defaults to 60.
        - `max_result_bytes` is the most bytes of an answer that the model reads. It defaults to
          65,536.
        - `before` lists functions that run before the tool, in order, and hold its rules. Each
          takes the arguments that it names, and a `ToolContext` parameter, and calls
          `context.deny` or `context.confirm`. Several tools can list the same function.

        Call `context.deny(reason)` to refuse a call, or `context.confirm(message)` to have a person
        confirm it first. Test a tool with `wardrik.testing.call_tool`.
        """

        def add(function: Function) -> Function:
            tool = Tool.from_function(
                function,
                name=name,
                title=title,
                description=description,
                read_only=read_only,
                idempotent=idempotent,
                open_world=open_world,
                timeout=timeout,
                max_result_bytes=max_result_bytes,
                before=before,
            )
            self._worker.add(tool)
            setattr(function, TOOL, tool)
            return function

        return add

    def policy(
        self,
        *patterns: str,
        name: str | None = None,
        description: str | None = None,
        before: Sequence[Callable[..., Any]] = (),
    ) -> Callable[[Function], Function]:
        """Serve the decorated function as an app policy for the calls that `patterns` match.

            @wardrik.policy("crm/delete_subscriber")
            def subscriber_deletion(subscriber_ids: list[int], context: ToolContext) -> None:
                if len(subscriber_ids) > 1:
                    context.confirm(
                        f"You are about to delete {len(subscriber_ids)} subscribers. Are you sure?",
                        phrase="DO IT!",
                    )

        An app policy decides how a person is asked about calls that your app doesn't run, such as
        the calls to an MCP server's tools. Agents never get it as a tool. Each pattern uses the
        tool names of the agent's policy, such as `crm/delete_*`.

        When the agent's policy holds a matching call for a person, the server calls the function
        with the held call's arguments. The function takes the arguments that it names and ignores
        the others. `context.name` is the held call's name. The function answers in one of three
        ways:

        1. `context.confirm(message)` sets what the person reads. With `phrase`, the person must
           type the phrase.
        2. `context.deny(reason)` refuses the call. The model reads the reason.
        3. Anything else, such as returning, keeps the ask that the agent's policy set.

        An app policy can't let a call run. If no worker that serves it answers, the person gets the
        plain ask, and a refusal is lost. Put a limit that must always hold in the agent's policy,
        under `deny`. An exception that the function raises refuses the call.

        - `name` defaults to the function's name.
        - `before` lists functions that run first.
        """

        def add(function: Function) -> Function:
            policy = Tool.from_policy(
                function, patterns=patterns, name=name, description=description, before=before
            )
            self._worker.add(policy)
            setattr(function, TOOL, policy)
            return function

        return add

    async def work(self) -> None:
        """Answer calls to the tools added with `tool`, until the process or the task stops.

        `work` reconnects after a drop. Raises a `WardrikError` if the server refuses the token.
        """
        await self._worker.work_async(self._http.server)

    async def stop(self, timeout: float = 25) -> None:
        """Stop `work`, from another task or thread.

        `stop` lists no tools, so the server sends no new calls, waits up to `timeout` seconds for
        the calls that are running, then disconnects.
        """
        await self._worker.stop_async(timeout)

    def handler(self, *, secret: str | Sequence[str] | None = None) -> Handler:
        """Return an ASGI app that answers calls to the tools added with `tool`.

            app.add_route("/wardrik/tools", wardrik.handler(), methods=["POST"])

        Each call is one signed HTTP request from the server. Add the app with `add_route` at the
        URL that the deployment's `workers:` setting names, because `app.mount` redirects the URL
        without its trailing slash. Use it in place of `work` when the server can reach your app
        and every tool answers within your HTTP timeout.

        - `secret` is the secret that the server signs each request with, which starts with
          `whsec_`. Pass a list while you rotate the secret: the app accepts a request that any of
          them signed. It defaults to `WARDRIK_WORKER_SECRET`.

        The app refuses a request that isn't signed, or was signed more than five minutes ago, with
        `401`. A synchronous tool runs in a thread. A tool's `context.cancelled` is never set: if
        the server stops waiting, it closes the connection. Raises a `ValueError` without a secret.
        """
        return Handler(self._worker, secret)

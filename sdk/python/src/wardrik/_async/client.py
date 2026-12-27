"""The client."""

from __future__ import annotations

import os
from collections.abc import Callable
from types import TracebackType
from typing import Any, Self

import httpx2

from .._endpoint import Credentials, Endpoint
from .._request import read_server
from .._rules import Decide
from .._tools import Function, Tool
from .._worker import Worker
from .agent import AsyncAgent
from .http import AsyncHttp
from .operations import AsyncOperations
from .runner import AsyncRunner


class AsyncWardrik(AsyncOperations):
    """A client for one Wardrik server.

        async with AsyncWardrik() as wardrik:
            reply = await wardrik.agent("agt_support").reply(content="What's on fire?")

    - `url` defaults to `WARDRIK_URL`, then `http://127.0.0.1:4747`. The URL can carry the token, as
      in `https://wdk_...@agents.example.com`.
    - `token` defaults to the token in the URL, then `WARDRIK_TOKEN`.
    - `user` is the person an app token acts for, by their ID in your app. Leave it out for any
      other token.
    - `name` is this process's name as a tool worker.
    - `timeout` is the number of seconds that a request may take.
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
        http_client: httpx2.AsyncClient | None = None,
    ) -> None:
        server = read_server(
            url or os.environ.get("WARDRIK_URL") or "http://127.0.0.1:4747",
            token or os.environ.get("WARDRIK_TOKEN"),
        )
        self._http = AsyncHttp(http_client or httpx2.AsyncClient(timeout=timeout), server, user)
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
            http_client=self._http.client,
        )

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
        timeout: float | None = None,
        max_result_bytes: int | None = None,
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
        - `timeout` is the number of seconds that the server waits for an answer. It defaults to 60.
        - `max_result_bytes` is the most bytes of an answer that the model reads. It defaults to
          65,536.
        """

        def add(function: Function) -> Function:
            tool = Tool.from_function(
                function,
                name=name,
                title=title,
                description=description,
                read_only=read_only,
                idempotent=idempotent,
                timeout=timeout,
                max_result_bytes=max_result_bytes,
            )
            self._worker.add(tool)
            return function

        return add

    def rule(self, name: str) -> Callable[[Decide], Decide]:
        """Answer the app rule `name` with the decorated function.

        An app rule is code in this process that decides a tool call before it runs. A policy names
        the app rule in `app_rules`, with the tools it decides.

            @wardrik.rule("refunds")
            def refunds(call: types.CallDecide) -> types.CallDecision:
                if call["call"]["arguments"]["amount"] > 10_000:
                    return {"effect": "ask", "message": "Refunds over $100 need a person."}
                return {"effect": "allow"}

        The function can be `async`. Return `allow`, `ask` or `deny`. Raise an exception to have the
        deployment apply the app rule's `on_failure`. `work` answers the app rule over the worker's
        socket, and `endpoint` answers it for the deployment's broker.
        """

        def add(decide: Decide) -> Decide:
            self._worker.add_rule(name, decide)
            return decide

        return add

    def endpoint(self, *, secret: str, credentials: Credentials | None = None) -> Endpoint:
        """Return an ASGI app for the deployment's broker.

        The app answers the app rules added with `rule`, and credential requests with
        `credentials`. It refuses a request that `secret` doesn't sign. config.yaml's `broker` lists
        the app rules it answers in `app_rules`.

            app = wardrik.endpoint(secret=os.environ["BROKER_SECRET"])
        """
        return Endpoint(self._worker.rules, secret, credentials)

    async def work(self) -> None:
        """Answer calls to the tools added with `tool`, and the app rules added with `rule`, until
        the process or the task stops.

        `work` reconnects after a drop. Raises a `WardrikError` if the server refuses the token.
        """
        await self._worker.work_async(self._http.server)

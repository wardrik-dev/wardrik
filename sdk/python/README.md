# Wardrik SDK for Python

The Python client for [Wardrik](https://github.com/wardrik-dev/wardrik), the open-source server for
running agents. Send agents messages, and let them call functions in your app.

```sh
pip install wardrik
```

The SDK runs on Python 3.11 and later.

## Connect

Start a [Wardrik daemon](https://docs.wardrik.tech/getting-started/quickstart/) and configure its
model provider key. Create a token for your app where the daemon runs. The command prints the token
once:

```sh
wardrik token create my-app --subject user:default/@my-app
```

Put the token in the server's URL, before the `@`:

```sh
export WARDRIK_URL=http://wdk_...@127.0.0.1:4747
```

```python
from wardrik import Wardrik

wardrik = Wardrik()
```

- `url` defaults to `WARDRIK_URL`, then `http://127.0.0.1:4747`.
- `token` defaults to the token in the URL, then `WARDRIK_TOKEN`.
- Without a token, `Wardrik()` raises a `ValueError`. It also raises one if the URL carries a token
  and `token` or `WARDRIK_TOKEN` gives another.

## Agents

Make an agent with `agents.create`. It takes the owner and the agent's name and definition, and
returns the agent's record. The daemon generates the agent's ID:

```python
record = wardrik.agents.create(
    "default",
    name="support",
    model="anthropic:claude-haiku-4-5",
    instructions="Answer questions about orders, in plain words.",
)
agent = wardrik.agent(record["id"])

reply = agent.reply(content="How do I return an order?")
if reply.status == "completed":
    print(reply.text)

for event in agent.stream(content="And how long does it take?"):
    if event["type"] == "wardrik.message.delta":
        print(event["data"]["delta"], end="")
```

- `ask` queues a message. `stream` yields the events of the run that answers the message. `reply`
  returns when that run ends or waits for a person.
- `reply.status` is `"completed"`, `"waiting"`, `"failed"` or `"cancelled"`. Each status has its own
  class, such as `CompletedReply`, so a type checker knows which fields the reply has.
- When the run waits for a person, `reply.interrupts` lists the calls. Answer each one with
  `agent.approve(interrupt["id"])` or `agent.deny(interrupt["id"], reason="...")`.
- An agent's name is unique in its org. `wardrik.agents.find("default", name="support")` finds it.

Each conversation has its own history, and uses the agent's definition:

```python
from wardrik import new_conversation_id

chat = wardrik.agent(record["id"], conversation=new_conversation_id())
chat.reply(content="Where is order 1042?")
```

### Read a conversation

`timeline` reads the newest 20 items of a conversation, oldest first. Each item is a message that
someone sent or a run that answered:

```python
page = chat.timeline()
if page["more"]:
    older = chat.timeline(before=page["items"][0]["id"])

for each in chat.each_timeline_page(limit=100):
    print(len(each["items"]))
```

- `limit` sets how many items a page holds.
- `more` is true when the conversation has older items. `before`, the ID of a page's first item,
  reads the page before it.
- `each_timeline_page` yields every page, newest first. It reads the next page only when the loop
  asks for it.
- `stream_timeline` starts from the newest page, then follows each change as it happens.

## Async

`AsyncWardrik` has the same methods. Await the ones that make a request, and use `async for` with a
stream:

```python
import asyncio

from wardrik import AsyncWardrik


async def main() -> None:
    async with AsyncWardrik() as wardrik:
        [record] = await wardrik.agents.find("default", name="support")
        async for event in wardrik.agent(record["id"]).stream(content="Hi"):
            print(event["type"])


asyncio.run(main())
```

## Tools

Agents can call functions in your app. The function's annotations are the schema of its arguments,
and the model reads its docstring:

```python
import threading


@wardrik.tool(read_only=True)
def find_order(number: str) -> dict[str, str]:
    """Find an order by its number."""
    return {"number": number, "status": "shipped"}


threading.Thread(target=wardrik.work, daemon=True).start()
```

- `work` answers calls until the process stops, and reconnects after a drop. In a program that only
  runs tools, call `wardrik.work()` directly. With `AsyncWardrik`, run it as a task.
- `wardrik.stop(timeout=25)`, from another thread, stops `work` without losing calls. The worker
  lists no tools, so Wardrik sends new calls to other workers, waits up to `timeout` seconds for the
  calls that are running, then disconnects. With `AsyncWardrik`, `await wardrik.stop()` from another
  task. Call it on `SIGTERM` before the process exits.
- Agents whose `tools` include `workers/*` or `workers/find_order` can call the function.
- Return a string or any value that converts to JSON. Raise an exception to fail the call. The model
  reads the exception's message.
- A tool that isn't `read_only` waits for a person's approval, unless the agent's policy allows it.
- If a dropped connection interrupts a call, Wardrik runs the call again only if the tool is
  `idempotent` or `read_only`.
- Wardrik waits 60 seconds for an answer. Set `timeout`, in seconds, on a tool that takes longer.
- To describe an argument, annotate it with Pydantic's `Field`, such as
  `Annotated[str, Field(description="The order's number.")]`.

A parameter annotated with `ToolContext` gets the call's context:

```python
from wardrik import ToolContext


@wardrik.tool(idempotent=True)
def refund_order(number: str, context: ToolContext) -> str:
    """Refund an order in full."""
    print(f"Refunding {number} for {context.agent} under {context.idempotency_key}")
    return "Refunded."
```

- `context.idempotency_key` is the same each time Wardrik runs the call. Pass it to whatever the tool
  changes.
- `context.cost(0.02)` reports what the call cost in US dollars. The cost counts toward the agent's
  budget.
- `context.cancelled` is set when Wardrik stops waiting for the call. Python can't stop a running
  thread, so a long function that isn't `async` should check it.
- `context.id` is the call's ID, `context.conversation` its conversation, and `context.user` the
  person or principal the call acts for.
- `context.metadata` is the `metadata` your app attached to the message that started the run, such as
  `agent.ask(content="Refund order A1.", metadata={"account": "acct_7"})`.
- A tool's results are trusted. Pass `open_world=True` to `tool` for a tool whose results always hold
  content from strangers, such as web pages, and call `context.label("outside")` on a result that
  holds such content only this time, such as a customer's email. After such a result, the agent's
  gated calls need a person's approval, unless its policy lists them under `allow_after`.

### Answer calls over HTTP

`handler` returns an ASGI app that answers calls to the same tools over signed HTTP requests, so
your app keeps no socket open. The deployment lists your app's URL under `workers:` in its
`config.yaml`, and signs each request with a secret that your app also holds. This example adds the
app to a FastAPI app:

```python
import os

app.add_route(
    "/wardrik/tools",
    wardrik.handler(secret=os.environ["SHOP_WORKER_SECRET"]),
    methods=["POST"],
)
```

- `secret` defaults to `WARDRIK_WORKER_SECRET`. Pass a list while you rotate the secret.
- The app refuses a request that isn't signed with the secret, or was signed more than five
  minutes ago, with `401`.
- A function that isn't `async` runs in a thread, so a slow call doesn't hold up other requests.
- Each call must answer within your server's HTTP timeout. Use `work` for tools that take longer.
- `context.cancelled` is never set: if Wardrik stops waiting, it closes the connection.
- Add the app as a route, not with `app.mount`, which redirects `/wardrik/tools` to
  `/wardrik/tools/`.

### Deny or confirm a call

A tool can refuse a call, or have a person confirm it first. Write the rules as a function, and
list it in `before`. Each function in `before` runs before the tool, in order, with the arguments
that it names:

```python
def refund_limits(order_id: str, amount: float, context: ToolContext) -> None:
    if amount > 5000:
        context.deny("Refunds over $5,000 aren't allowed.")
    if amount > 500:
        context.confirm(f"Refund ${amount:g} on {order_id}?")


@wardrik.tool(before=[refund_limits])
def refund(order_id: str, amount: float, context: ToolContext) -> dict[str, object]:
    """Refund part of an order."""
    return {"order_id": order_id, "amount": amount, "refund": context.idempotency_key}
```

- `context.deny(reason)` stops the call. The model reads the reason as the call's denial.
- `context.confirm(message)` stops the call the first time, and the call waits for a person, who sees
  `message` on the same approval card as a policy's ask. If the person approves, Wardrik sends the
  call again with the same `id` and `idempotency_key`, `context.confirmed` is `True`, and `confirm`
  returns. If the person denies, the model reads their reason.
- Code before `confirm` runs on both runs, so call `confirm` before the tool changes anything.
- The agent's policy decides first. A tool can ask where the policy allows the call, but it can't
  skip the policy's ask or denial.
- `deny` and `confirm` raise. Don't catch what they raise.

### Test a tool

`call_tool` from `wardrik.testing` calls a tool without a server, and returns what the call came to:

```python
from wardrik.testing import ConfirmOutcome, OkOutcome, call_tool

assert call_tool(refund, order_id="A1", amount=600) == ConfirmOutcome(message="Refund $600 on A1?")
outcome = call_tool(
    refund, confirmed=True, context={"metadata": {"account": "acct_7"}}, order_id="A1", amount=600
)
assert outcome == OkOutcome(value={"order_id": "A1", "amount": 600, "refund": "call_test"})
```

The outcome is an `OkOutcome`, `DeniedOutcome`, `ConfirmOutcome` or `FailedOutcome`. Its `labels`
holds the labels that the call put on its result with `context.label`. In async code, await
`call_tool_async`.

## Events

A stream follows an agent's log. It reconnects after a drop and resumes after its `cursor`. This
example prints events until you stop it:

```python
with agent.stream_events(types=["wardrik.run.completed"]) as events:
    for event in events:
        print(event["id"], events.cursor)
```

- Save the cursor, and pass it as `after` to resume. Each event arrives at least once, so drop
  repeats by `event["id"]`.
- Without `after`, a stream starts at the end of the log.
- `wardrik.events.stream_list(agents=[...])` follows several agents.
- An event is a dictionary. A type checker knows the fields of `event["data"]` once you compare
  `event["type"]`.

## Other operations

Every operation of the HTTP API is a method. The methods that aren't on one agent are on namespaces,
such as `wardrik.conversations.list(agent="agt_...")`.

- Values in the path come first, and the rest are keywords.
- `wardrik.run("agent.ask", agent="agt_...", content="Hi")` runs any operation by its ID.
- A response with one field returns that field, so `interrupts.list` returns the list.
- For a field whose name is a Python keyword, pass a dictionary, such as
  `wardrik.agents.create("default", name="copy", **{"from": "agt_..."})`.
- `wardrik.types` has the type of every input, response and event.

## Acting for your app's people

With an app token, `as_user` names the person that a request acts for, by their ID in your app:

```python
wardrik.as_user("cust_42").agents.find("me")
```

## Export and erase a person's data

`export_data` yields everything the deployment holds about the person a client acts for, one line
at a time, and `erase_data` deletes it:

```python
lines = list(wardrik.as_user("cust_42").export_data())
erasure = wardrik.as_user("cust_42").erase_data()
```

- A secret's line has its name and kind, never its value.
- If the export ends before its last line, iterating raises `ValueError`.
- `erasure["removed"]` counts what the erasure deleted, and `erasure["kept"]` lists what it kept
  and why. Calling `erase_data` again removes nothing more.
- `AsyncWardrik` has the same methods: iterate `export_data()` with `async for`, and await
  `erase_data()`.

## Chat with the AI SDK

`wardrik.ai` connects an agent to the `useChat` hook of the [AI SDK](https://ai-sdk.dev), so a React
page can show the agent's replies and tool calls, and let people approve them. This is the route that
`useChat` calls, in FastAPI:

```python
from fastapi import FastAPI, Request
from fastapi.responses import StreamingResponse
from wardrik.ai import HEADERS, stream_ui_messages

app = FastAPI()
wardrik = AsyncWardrik()


@app.post("/api/chat")
async def chat(request: Request) -> StreamingResponse:
    body = await request.json()
    agent = wardrik.agent("agt_...", conversation=body["id"])
    return StreamingResponse(stream_ui_messages(agent, body["messages"]), headers=HEADERS)
```

- `load_ui_messages(agent)` returns the newest 20 messages as messages for `useChat`.
  `load_ui_messages(agent, before=messages[0]["id"])` returns the messages before them.
- Both functions also take an agent of the blocking client, for Flask or Django.
- [Chat with the AI SDK](https://docs.wardrik.tech/build/ai-sdk/) builds the whole app.

## Errors

A refused request raises a subclass of `WardrikError`, such as `NotFoundError` or `ForbiddenError`,
with `status`, `type`, `message` and `request_id`. A request that gets no answer raises an
`httpx2.TransportError`.

If the server answers `503` with a `Retry-After` header, for example when an agent is busy starting,
the client waits that many seconds and sends the request again, up to 2 times. Then it raises
`UnavailableError`. Set `max_retries` in `Wardrik()` to change how many times. A message sent again
keeps its `id`, so the agent gets it once.

## Development

`src/wardrik/types.py`, the operations and the errors are generated from
`../../packages/wardrik_protocol/priv/v1` and the daemon's `openapi.json`. The blocking client in
`src/wardrik/_sync` is generated from `src/wardrik/_async`. Run these commands from a repository
checkout:

```sh
uv run scripts/generate.py  # after the protocol or src/wardrik/_async changes
uv run scripts/check.py     # generated code, format, lint, types and tests
```

## Related

- [HTTP API and SDK guide](https://docs.wardrik.tech/build/http-api/)
- [Tools in your app](https://docs.wardrik.tech/build/tool-workers/)
- [Events reference](https://docs.wardrik.tech/reference/events/)
- [`@wardrik/sdk`](https://www.npmjs.com/package/@wardrik/sdk), the TypeScript SDK
- [`wardrik` on RubyGems](https://rubygems.org/gems/wardrik), the Ruby SDK

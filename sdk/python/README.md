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
- Agents whose `tools` include `workers/*` or `workers/find_order` can call the function.
- Return a string or any value that converts to JSON. Raise an exception to fail the call. The model
  reads the exception's message.
- A tool that isn't `read_only` waits for a person's approval, unless the agent's policy allows it.
- If a dropped connection interrupts a call, Wardrik runs the call again only if the tool is
  `idempotent` or `read_only`.
- Wardrik waits 60 seconds for an answer. Set `timeout`, in seconds, on a tool that takes longer.
- To describe an argument, annotate it with Pydantic's `Field`, as in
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
- For a field whose name is a Python keyword, pass a dictionary, as in
  `wardrik.agents.create("default", name="copy", **{"from": "agt_..."})`.
- `wardrik.types` has the type of every input, response and event.

## Acting for your app's people

With an app token, `as_user` names the person that a request acts for, by their ID in your app:

```python
wardrik.as_user("cust_42").agents.find("me")
```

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

- `load_ui_messages(agent)` returns the conversation's history as messages for `useChat`.
- Both functions also take an agent of the blocking client, for Flask or Django.
- [Chat with the AI SDK](https://docs.wardrik.tech/build/ai-sdk/) builds the whole app.

## Errors

A refused request raises a subclass of `WardrikError`, such as `NotFoundError` or `ForbiddenError`,
with `status`, `type`, `message` and `request_id`. A request that gets no answer raises an
`httpx2.TransportError`.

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
- [`@wardrik/sdk`](https://www.npmjs.com/package/@wardrik/sdk), the TypeScript client

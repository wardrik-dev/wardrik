# Wardrik SDK for TypeScript

The TypeScript client for [Wardrik](https://github.com/wardrik-dev/wardrik), the open-source server for
running agents. Send agents messages, and let them call functions in your app.

```sh
npm install @wardrik/sdk zod
```

Runs on Node 22.18+, Bun or Deno. `zod` 4 is a peer dependency, for tool inputs.

## Connect

Start a [Wardrik daemon](https://docs.wardrik.tech/getting-started/quickstart/) and configure its model provider key.
Create a token for your app where the daemon runs. The command prints the token once:

```sh
wardrik token create my-app --subject user:default/@my-app
```

Put the token in the server's URL, before the `@`:

```sh
export WARDRIK_URL=http://wdk_...@127.0.0.1:4747
```

Save the connection and agent examples below in `agent.ts`, then run `node agent.ts` on Node 22.18+.

```ts
import { Wardrik } from "@wardrik/sdk";

const wardrik = new Wardrik();
```

* `url` defaults to `WARDRIK_URL`, then `http://127.0.0.1:4747`.
* `token` defaults to the token in the URL, then `WARDRIK_TOKEN`. It is sent as
  `Authorization: Bearer`, and the client calls the URL without it.
* The token in a URL is its password, with any name before it, such as
  `https://:wdk_...@agents.example.com`, or its name if it has no password.
* Without a token, `new Wardrik()` throws a `TypeError`. It also throws one if the URL carries a
  token and `token` or `WARDRIK_TOKEN` gives another.

## Agents

Make an agent with `agents.create`. It takes the owner and the agent's name and definition, and
returns the agent's record. The daemon generates the agent's ID:

```ts
const { id } = await wardrik.agents.create("acme", {
  name: "support",
  display_name: "Support",
  model: "anthropic:claude-sonnet-4-5",
});

const [support] = await wardrik.agents.find("acme", { name: "support" });
```

* An agent's name is unique in its org. `display_name` is the name people see.
* `"me"` names the caller as the owner, such as `wardrik.agents.create("me", ...)`.
* `agents.create` and `agents.find` are served by the Wardrik daemon and Wardrik Cloud. So are
  `tokens.*`, `ceilings.list` and `connections.pair`. An app that embeds Wardrik and serves its
  routes itself doesn't serve them.

Then use the agent by its ID:

```ts
const agent = wardrik.agent(id);

await agent.define({
  model: "anthropic:claude-sonnet-4-5",
  instructions: "You watch the incident queue.",
  tools: ["linear/*", "workers/*"],
});

const reply = await agent.reply("Anything on fire?");
if (reply.status === "completed") console.log(reply.text);

for await (const event of agent.stream("And now?")) {
  if (event.type === "wardrik.message.delta") process.stdout.write(event.data.delta);
}
```

* `ask` queues a message. `stream` yields the events of the run that answers it. `reply` resolves when that run ends.
* When the run waits for a person, `reply.status` is `"waiting"` and `reply.interrupts` lists the calls.
  Answer with `agent.approve(interrupt.id)` or `agent.deny(interrupt.id)`.
* An interrupt with reason `authorization` waits for a person to connect an account.
  `agent.authorization(interrupt.id)` returns the `{ url, code? }` to show that person.
* Pass the agent's ID. The daemon generates each agent's ID when it creates the agent, so `define`
  changes an existing agent. An app that serves Wardrik's routes itself may let you choose IDs.

## Conversations

Continue in the same file, using the connected client:

```ts
const thread = wardrik.agent("agt_support", { conversation: "C1-1696.1234" });

await thread.reply("Is the deploy done?");
await thread.clear();
```

* Each conversation has its own history and shares the agent's definition.
* `define`, `forget`, `spawn` and the trigger methods always act on the agent.

To start a new conversation, make its ID with `newConversationId`. The conversation begins with
its first message, and takes its title from that message:

```ts
import { newConversationId } from "@wardrik/sdk";

const chat = wardrik.agent("agt_support", { conversation: newConversationId() });
await chat.reply("Draft the release notes.");

const { conversations } = await wardrik.conversations.list({ agent: "agt_support" });
```

`conversations.list` lists conversations by title, the one with the latest message first. It takes
`sender` to list the conversations a person started, and `query` to find titles that contain some
text.

### Read a conversation

`timeline` reads the newest 20 items of a conversation, oldest first. Each item is a message that
someone sent or a run that answered:

```ts
const page = await chat.timeline();
const older = page.more ? await chat.timeline({ before: page.items[0]!.id }) : undefined;

for await (const each of chat.eachTimelinePage({ limit: 100 })) console.log(each.items.length);
```

* `limit` sets how many items a page holds.
* `more` is `true` when the conversation has older items. `before`, the ID of a page's first item,
  reads the page before it.
* `eachTimelinePage` yields every page, newest first. It reads the next page only when the loop
  asks for it.
* `streamTimeline` starts from the newest page, then follows each change as it happens.

## Chat with the AI SDK

`@wardrik/sdk/ai` connects a Wardrik agent to the `useChat` hook of the [AI SDK](https://ai-sdk.dev).
It needs version 7 of the `ai` package:

```sh
npm install @wardrik/sdk ai
```

A Next.js route handler, in `app/api/chat/route.ts`:

```ts
import { Wardrik } from "@wardrik/sdk";
import { toUIMessageStreamResponse } from "@wardrik/sdk/ai";

const wardrik = new Wardrik();

export async function POST(request: Request) {
  const { id, messages } = await request.json();
  const agent = wardrik.agent(process.env.WARDRIK_AGENT!, { conversation: id });
  return toUIMessageStreamResponse(agent, messages, { signal: request.signal });
}
```

A page that chats with the agent, and shows Approve and Deny buttons on a tool call that waits for approval:

```tsx
"use client";
import { useChat } from "@ai-sdk/react";
import { lastAssistantMessageIsCompleteWithApprovalResponses } from "ai";
import type { WardrikUIMessage } from "@wardrik/sdk/ai";

export default function Chat() {
  const { messages, sendMessage, addToolApprovalResponse } = useChat<WardrikUIMessage>({
    sendAutomaticallyWhen: lastAssistantMessageIsCompleteWithApprovalResponses,
  });

  return (
    <>
      {messages.map((message) =>
        message.parts.map((part, index) => {
          if (part.type === "text") return <p key={index}>{part.text}</p>;
          if (part.type === "dynamic-tool" && part.state === "approval-requested")
            return (
              <p key={index}>
                {part.approval.requestReason}{" "}
                <button onClick={() => addToolApprovalResponse({ id: part.approval.id, approved: true })}>Approve</button>
                <button onClick={() => addToolApprovalResponse({ id: part.approval.id, approved: false })}>Deny</button>
              </p>
            );
          return null;
        }),
      )}
      <form onSubmit={(event) => { event.preventDefault(); sendMessage({ text: new FormData(event.currentTarget).get("text") as string }); }}>
        <input name="text" />
      </form>
    </>
  );
}
```

* The chat's `id` is used as the ID of the agent's conversation, so each chat has its own history.
  Wardrik keeps the history, so the route sends only the person's last message to the agent.
* The agent's text, reasoning and tool calls stream into the chat as AI SDK message parts. Each
  tool call is a `dynamic-tool` part.
* When the agent's policy holds a tool call for approval, the tool call's part is in the
  `approval-requested` state. The route approves or denies the call with the route's own token.
* `loadUIMessages(agent)` reads the newest 20 messages as messages for `useChat`, so that a reload
  shows the conversation's history. `loadUIMessages(agent, { before: messages[0]?.id })` loads the
  messages before them.
* The route's token can read every conversation of the agent. Before the route passes a chat ID to
  Wardrik, check that the signed-in person is allowed to use that chat.

[Chat with the AI SDK](https://docs.wardrik.tech/build/ai-sdk/) explains each part, approvals,
errors and limitations.

## Other operations

The following fragments use the connected `wardrik` client.

Every operation in the protocol is a method. Those not on an agent live on namespaces:

```ts
const { agents, next } = await wardrik.agents.list({ limit: 100 });
const more = next ? await wardrik.agents.list({ limit: 100, after: next }) : undefined;

await wardrik.run("agent.ask", { agent: "agt_support", conversation: "C1", content: "Hi" });
```

* A response with one field resolves to that field, so `interrupts.list` resolves to the list.
* `wardrik.run(id, input)` runs any operation by its ID.

## Export and erase a person's data

With an app token, `exportData` reads everything the deployment holds about the person a client
acts for, one line at a time, and `eraseData` deletes it:

```ts
const lines = [];
for await (const line of wardrik.as("cust_42").exportData()) lines.push(line);

const { removed, kept } = await wardrik.as("cust_42").eraseData();
```

* A secret's line has its name and kind, never its value.
* If the export ends before its last line, iterating throws a `TypeError`.
* `removed` counts what the erasure deleted, and `kept` lists what it kept and why. Calling
  `eraseData` again removes nothing more.

## Events

Continue with the client and agent above. This stream runs for 30 seconds:

```ts
for await (const event of agent.streamEvents({}, { signal: AbortSignal.timeout(30_000) })) {
  console.log(event.type, event.data);
}
```

* Checking `event.type` narrows `event.data`.
* A stream reconnects on its own and resumes after its `cursor`. Save it and pass it back as `after`.
* Without `after`, a stream starts at the end of the log.
* Deltas and tool progress are not resent after a reconnect. `wardrik.message.completed` has the whole text.
* `wardrik.events.dropped` means that events after your cursor were trimmed from the log.

Database integration fragment: implement `db.transaction`, `insertRun`, `saveCursor`, and `cursor` in your app.
Save the event and cursor in one transaction:

```ts
await wardrik.listen(
  {
    "wardrik.run.completed": async (event, cursor) => {
      await db.transaction(async (tx) => {
        await tx.insertRun(event.id, event.data);
        await tx.saveCursor("runs", cursor);
      });
    },
  },
  { agents: ["agt_support"], after: await db.cursor("runs") },
);
```

Each event arrives at least once. Drop repeats by `event.id`.

To backfill, read pages until one is empty. This fragment logs each event:

```ts
for (let after: string | undefined; ; ) {
  const page = await wardrik.events.list({ agents: ["agt_support"], after, limit: 500 });
  if (page.events.length === 0) break;
  for (const event of page.events) console.log(event.type, event.data);
  after = page.next;
}
```

## Tools

This worker uses a read-only tool and stops after 30 seconds. Use the connected client above.

```ts
import { z } from "zod";

wardrik.tool({
  name: "order_status",
  description: "Return an example order status.",
  input: z.object({ orderId: z.string() }),
  readOnly: true,
  execute: ({ orderId }) => ({ orderId, status: "shipped" }),
});

await wardrik.work({ signal: AbortSignal.timeout(30_000) });
```

* `work` keeps a WebSocket open and answers calls until `signal` aborts. It reconnects on its own.
* `await wardrik.stop({ timeout: 25_000 })` stops `work` without losing calls. The worker lists no
  tools, so Wardrik sends new calls to other workers, waits up to `timeout` milliseconds for the
  calls that are running, then closes the socket. Call it on `SIGTERM` before the process exits.
* Agents whose `tools` include `workers/*` see the tool as `workers__order_status`.
* Return an object or a string. Throw to fail the call.
* A tool not marked `readOnly` waits for a person's approval, unless the agent's policy allows it.
* `context.agent`, in `execute`'s second argument, is the calling agent's ID. Use it to scope data per agent.
* If a dropped socket interrupts a call, Wardrik runs the call again only if the tool is
  `idempotent` or `readOnly`. The call gets the same `idempotencyKey`.
* Wardrik waits 60 seconds for a call's answer. Set `timeout`, in milliseconds, on a tool that
  takes longer. Wardrik cancels a call that takes longer, and treats the call as interrupted.
* The model reads 64 KiB of an answer. Set `maxResultBytes` on a tool whose answers need more.
  For a longer answer, the model reads the start and the end, and Wardrik tells the model how much
  was left out.
* A tool's results are trusted. Set `openWorld: true` on a tool whose results always hold content
  from strangers, such as web pages, and call `context.label("outside")` on a result that holds
  such content only this time, such as a customer's email. After such a result, the agent's gated
  calls need a person's approval, unless its policy lists them under `allow_after`.

### Answer calls over HTTP

`handler` answers calls to the same tools over signed HTTP requests, so your app keeps no socket
open. The deployment lists your app's URL under `workers:` in its `config.yaml`, and signs each
request with a secret that your app also holds. This example mounts the handler in a Hono app:

```ts
const tools = wardrik.handler({ secret: process.env.SHOP_WORKER_SECRET });
app.post("/wardrik/tools", (c) => tools(c.req.raw));
```

* `handler` returns a function that takes a `Request` and returns a `Response`. Any server that
  speaks fetch, such as Hono, Bun or Deno, can serve it.
* `secret` defaults to `WARDRIK_WORKER_SECRET`. Pass a list while you rotate the secret.
* The handler refuses a request that isn't signed with the secret, or was signed more than five
  minutes ago, with `401`.
* Each call must answer within your server's HTTP timeout. Use `work` for tools that take longer.
* `context.signal` never aborts: if Wardrik stops waiting, it closes the connection.

### Deny or confirm a call

A tool can refuse a call, or have a person confirm it first. Write the rules as a function, and
list it in `before`, which runs before `execute`:

```ts
import type { ToolContext, ToolDefinition } from "@wardrik/sdk";

const input = z.object({ orderId: z.string(), amount: z.number() });
type Refund = z.infer<typeof input>;

function refundLimits({ orderId, amount }: Refund, context: ToolContext) {
  if (amount > 5_000) context.deny("Refunds over $5,000 aren't allowed.");
  if (amount > 500) context.confirm(`Refund $${amount} on ${orderId}?`);
}

const refund: ToolDefinition<typeof input> = {
  name: "refund",
  description: "Refund part of an order.",
  input,
  before: [refundLimits],
  execute: ({ orderId, amount }, context) => ({ orderId, amount, refund: context.idempotencyKey }),
};

wardrik.tool(refund);
```

* `before` functions run in order, with the same arguments and context as `execute`. Several tools can
  list the same function.
* `context.deny(reason)` stops the call. The model reads the reason as the call's denial.
* `context.confirm(message)` stops the call the first time, and the call waits for a person, who sees
  `message` on the same approval card as a policy's ask. If the person approves, Wardrik sends the
  call again with the same `id` and `idempotencyKey`, `context.confirmed` is `true`, and `confirm`
  returns.
  If the person denies, the model reads their reason.
* Code before `confirm` runs on both runs, so call `confirm` before the tool changes anything.
* The agent's policy decides first. A tool can ask where the policy allows the call, but it can't
  skip the policy's ask or denial.
* `deny` and `confirm` throw. Don't catch what they throw.

The context also has the call's `id`, its `conversation`, its `user` (the person or principal the
call acts for), and the `metadata` your app attached to the message that started the run:

```ts
await agent.reply({ content: "Refund order A1.", metadata: { account: "acct_7" } });
```

### Test a tool

`callTool` from `@wardrik/sdk/testing` calls a tool without a server, and resolves to what the call
came to:

```ts
import { callTool } from "@wardrik/sdk/testing";

await callTool(refund, { orderId: "A1", amount: 600 });
// { status: "confirm", message: "Refund $600 on A1?", labels: [] }
await callTool(refund, { orderId: "A1", amount: 600 }, { confirmed: true });
// { status: "ok", value: { orderId: "A1", amount: 600, refund: "call_test" }, labels: [] }
```

The status is `ok`, `denied`, `confirm` or `failed`. `labels` holds the labels that the call put on
its result with `context.label`.

From a repository checkout, run the simulated refund example:

```sh
npm ci
node examples/refund.ts
```

The example starts a worker and an agent together, and approves the example calls automatically. It
doesn't issue real refunds.

## Errors

A refused request throws a `WardrikError` with `status`, `type` (like `not_found` or `forbidden`) and `requestId`.

If the server answers `503` with a `Retry-After` header, for example when an agent is busy starting,
the client waits that many seconds and sends the request again, up to 2 times. Set `maxRetries` in
`new Wardrik()` to change how many times. A message sent again keeps its `id`, so the agent gets it
once.

## Development

Run these commands from a repository checkout:

`src/protocol.ts` and `src/operations.ts` are generated from `../../packages/wardrik_protocol/priv/v1`, or `WARDRIK_PROTOCOL`.

```sh
npm ci
npm run generate  # after the protocol changes
npm run check     # generated code, types, tests
npm run build     # dist/
```

## Related

- [HTTP API and SDK guide](https://docs.wardrik.tech/build/http-api/)
- [Tools in your app](https://docs.wardrik.tech/build/tool-workers/)
- [Events reference](https://docs.wardrik.tech/reference/events/)
- [Chat with the AI SDK](https://docs.wardrik.tech/build/ai-sdk/)
- [SDK reference](https://docs.wardrik.tech/sdk/typescript/readme/)
- [`@wardrik/sdk/ai` reference](https://docs.wardrik.tech/sdk/typescript-ai/readme/)
- [`wardrik` on PyPI](https://pypi.org/project/wardrik/), the Python SDK
- [`wardrik` on RubyGems](https://rubygems.org/gems/wardrik), the Ruby SDK

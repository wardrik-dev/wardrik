---
title: Chat with the AI SDK
description: "Serve a Wardrik agent to the AI SDK's useChat hook, stream the agent's replies and tool calls into a Next.js page, and let people approve tool calls in the chat."
sidebar:
  order: 5
---

The `@wardrik/sdk/ai` module connects a Wardrik agent to the `useChat` hook of the
[AI SDK](https://ai-sdk.dev). With it, a page in your app can show the agent's replies, the
agent's reasoning and the agent's tool calls while the agent works. When the agent's policy holds
a tool call for approval, the call appears in the chat, and the person in the chat can approve it
or deny it there. Wardrik keeps the conversation's history, runs the tools and checks every tool
call against the agent's policy.

This guide builds a Next.js app that has one chat route and one chat page.

## Before you start

You need the following:

- A running Wardrik daemon, an agent and an API token. [Use the HTTP API](/build/http-api/) shows
  how to create the agent and the token.
- Next.js 15 or later, running on Node 22.18 or later.
- Version 7 of the AI SDK, which is the `ai` package and the `@ai-sdk/react` package.

Install the packages:

```sh
npm install @wardrik/sdk@0.1.0-rc.19 ai @ai-sdk/react
```

Put the daemon's URL, the API token and the agent's ID in the app's `.env.local` file:

```sh
WARDRIK_URL=http://127.0.0.1:4747
WARDRIK_TOKEN=wdk_...
WARDRIK_AGENT=agt_01JF8X5RQ2M3V9ZK0B7Y4T6WHN
```

The API token stays on your server. The browser only calls your app's own routes, and never
calls the Wardrik daemon directly.

## Add the chat route

The `useChat` hook sends each request to a route in your app. Create the route in
`app/api/chat/route.ts`:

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

The route works as follows:

- The `id` that `useChat` sends is the chat's ID. The route uses the chat's ID as the ID of the
  agent's conversation, so each chat has its own history in Wardrik.
- When the last message is from the person, the route sends that message to the agent. The route
  then streams the run that answers the message.
- When the last message is from the agent and the person has answered the agent's approval
  requests, the route approves or denies each tool call. The route then streams the rest of the
  run, which continues after the decisions.
- Wardrik keeps the conversation's history, so the route sends only the last message to the
  agent. The earlier messages that `useChat` sends are not used.

## Add the chat page

The chat component shows the messages and a form for new messages. When a tool call waits for
approval, the component shows the policy's reason and an Approve button and a Deny button.
Create the component in `app/chat/[id]/chat.tsx`:

```tsx
"use client";

import { useChat } from "@ai-sdk/react";
import type { WardrikUIMessage } from "@wardrik/sdk/ai";
import { lastAssistantMessageIsCompleteWithApprovalResponses } from "ai";

export function Chat({ id, messages }: { id: string; messages: WardrikUIMessage[] }) {
  const chat = useChat<WardrikUIMessage>({
    id,
    messages,
    sendAutomaticallyWhen: lastAssistantMessageIsCompleteWithApprovalResponses,
  });

  return (
    <main>
      {chat.messages.map((message) => (
        <div key={message.id}>
          {message.parts.map((part, index) => {
            if (part.type === "text") return <p key={index}>{part.text}</p>;
            if (part.type !== "dynamic-tool") return null;

            const approval = part.state === "approval-requested" ? part.approval : undefined;
            return (
              <p key={index}>
                {part.toolName}: {part.state}
                {approval && (
                  <>
                    {" "}{approval.requestReason}{" "}
                    <button onClick={() => chat.addToolApprovalResponse({ id: approval.id, approved: true })}>Approve</button>
                    <button onClick={() => chat.addToolApprovalResponse({ id: approval.id, approved: false })}>Deny</button>
                  </>
                )}
              </p>
            );
          })}
        </div>
      ))}
      <form
        onSubmit={(event) => {
          event.preventDefault();
          const form = event.currentTarget;
          chat.sendMessage({ text: new FormData(form).get("text") as string });
          form.reset();
        }}
      >
        <input name="text" placeholder="Message the agent" />
      </form>
    </main>
  );
}
```

The `sendAutomaticallyWhen` option tells `useChat` to send the person's answers to the route as
soon as the person has answered every tool call that waits for approval. The agent's run then
continues, and the rest of the run appears in the same message.

## Load the conversation

The page reads the conversation from Wardrik before it shows the chat, so that a reload shows the
conversation's history. Create the page in `app/chat/[id]/page.tsx`:

```tsx
import { Wardrik } from "@wardrik/sdk";
import { loadUIMessages } from "@wardrik/sdk/ai";
import { Chat } from "./chat";

const wardrik = new Wardrik();

export default async function Page({ params }: { params: Promise<{ id: string }> }) {
  const { id } = await params;
  const agent = wardrik.agent(process.env.WARDRIK_AGENT!, { conversation: id });
  return <Chat id={id} messages={await loadUIMessages(agent)} />;
}
```

A tool call that still waits for approval loads in the `approval-requested` state. The person can
answer the tool call after a reload, in the same way as before the reload.

## Try the chat

Start the app with `npm run dev`, and open `http://localhost:3000/chat/support-1`. The path's last
segment is the chat's ID, so `/chat/support-1` and `/chat/support-2` are two separate
conversations.

Send the agent a message. The agent's reply appears as the agent writes it. Each tool call that
the agent makes appears as a line with the tool's name and the call's state. When the agent's
policy holds a tool call for approval, the line shows the policy's reason with the Approve and
Deny buttons.

## What the chat shows

Each run of the agent becomes one assistant message in the chat. The parts of the message come
from the run's [events](/concepts/events/):

| What happens in the run | What the chat message contains |
| --- | --- |
| The model writes text, or reasons. | A `text` part, or a `reasoning` part. The text streams into the part as the model writes it. |
| The agent calls a tool. | A `dynamic-tool` part. The call's arguments are in the part's `input`. |
| The tool call runs. | The tool part's state becomes `output-available`. The tool's result is in the part's `output`. |
| The policy holds the tool call for approval. | The tool part's state becomes `approval-requested`. The policy's message is in `approval.requestReason`. |
| A person denies the tool call. | The tool part's state becomes `output-denied`. |
| The policy refuses the tool call, or the tool fails. | The tool part's state becomes `output-error`. The policy's reason or the tool's error is in the part's `errorText`. |
| The run waits for something other than an approval, such as an account to connect. | A `data-interrupt` part. The part's `data` has the interrupt's `id`, `reason` and `message`. |
| The agent suggests questions that the person might ask next. | A `data-prompts` part. The questions are in the part's `data.prompts`. |
| The run fails. | The stream ends with an `error` chunk. `useChat` returns the error as `error`. |

Pass `WardrikUIMessage` to `useChat` as its message type, as the chat component above does. With
this type, TypeScript knows the shape of the `data-interrupt` part and the `data-prompts` part.

## Approvals

- The person can give a reason with an answer:
  `addToolApprovalResponse({ id, approved, reason })`. The model reads the reason. On an approval,
  Wardrik passes the reason to the model as a note with the tool's result. On a denial, Wardrik
  passes the reason to the model in place of the tool's result.
- The route approves and denies tool calls with the route's own API token, and Wardrik records
  each decision under that token. The agent's [approvers](/concepts/approvals/) decide whether
  that token may approve or deny the agent's tool calls.

## Errors

A failed run ends the stream with an `error` chunk. A failed request from the route to the
Wardrik daemon also ends the stream with an `error` chunk. By default, the AI SDK hides the
error's text from the browser and shows a general message instead.

To show the error's text, pass an `onError` function to `toUIMessageStreamResponse`. This
example replaces the `return` line of the chat route above:

```ts
return toUIMessageStreamResponse(agent, messages, {
  signal: request.signal,
  onError: (error) => (error instanceof Error ? error.message : "The agent failed."),
});
```

## Serve each of your users

When your app serves many people, give each person an agent of their own, and act for them with
an [app token](/run/orgs/#app-tokens-act-for-your-own-users). One app token serves every person.
Each request names the person, and reaches only what that person owns.

```ts
const wardrik = new Wardrik({ token: process.env.WARDRIK_APP_TOKEN });

export async function POST(request: Request) {
  const { id, messages } = await request.json();
  const user = await signedInUser(request);
  const agent = wardrik.as(user.id).agent(user.agentId, { conversation: id });
  return toUIMessageStreamResponse(agent, messages, { signal: request.signal });
}
```

This example assumes your app's own `signedInUser` function, and that your app saved each
person's agent ID when it created their agent.

Create a person's agent once, when they sign up, and save its ID with the person:

```ts
const agent = await wardrik.as(user.id).agents.create("me", {
  name: `assistant-${user.id}`,
  display_name: "Assistant",
  model: "anthropic:claude-sonnet-5",
  instructions: "You help this customer with their orders.",
});

await saveAgentId(user.id, agent.id);
```

- `"me"` makes the person the agent's owner.
- Agent names are unique in an org, so each person's agent needs a name of its own, such as
  `assistant-cust_42`. `display_name` is the name people see.
- `saveAgentId` stands for your app's own code that stores the ID.

- `wardrik.as(user.id)` sends the person's ID in the `Wardrik-User` header with every request.
- The person approves or denies their own agent's tool calls in the chat, and Wardrik records
  each decision as theirs.
- One person can't read another person's agent or conversations, even with a chat ID they
  guessed.

## Limitations

- With a token for one user, the route can read every conversation of that user's agent. Before
  the route passes a chat ID to Wardrik, check that the signed-in person is allowed to use that
  chat, or act for each person with an app token.
- The route sends only the text of the person's message to the agent. Files that the person
  attaches in the chat are not sent.
- If the connection drops while the agent is working, the stream does not resume. Reload the page
  to read the conversation from Wardrik again.
- When the agent hands a task to a [delegate](/build/delegation/), the delegate's work does not
  appear in the chat.

## Related

- [The `@wardrik/sdk/ai` reference](/sdk/typescript-ai/readme/)
- [The TypeScript SDK reference](/sdk/typescript/readme/)
- [Approvals](/concepts/approvals/)
- [Events](/concepts/events/)

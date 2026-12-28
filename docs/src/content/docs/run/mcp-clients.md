---
title: Manage from an MCP client
description: "Connect Claude Code, Codex or another MCP client to the daemon, and manage agents, approvals, servers, secrets and tokens from it."
sidebar:
  order: 7.5
---

The daemon serves its whole HTTP API as MCP tools. Connect an MCP client, such as Claude Code or
Codex, to create and run agents, approve calls, and manage servers, secrets and tokens.

## Connect a client on the daemon's machine

`wardrik mcp serve` is an MCP server over stdio. The client starts it as a command. It needs no
token: it reaches the daemon the same way the `wardrik` command does.

For Claude Code:

```sh
claude mcp add --scope user wardrik -- wardrik mcp serve
```

For Codex:

```sh
codex mcp add wardrik -- wardrik mcp serve
```

- `wardrik mcp` prints these commands for the clients it finds on your `PATH`, with the full
  path of `wardrik`. `wardrik init` prints them too.
- `--scope user` adds the server for every project. Without it, Claude Code adds the server for
  the current directory only.
- For a client that reads a JSON file, such as Cursor, add a server with the command `wardrik`
  and the arguments `["mcp", "serve"]`:

  ```json
  {"mcpServers": {"wardrik": {"command": "wardrik", "args": ["mcp", "serve"]}}}
  ```

- The client can do everything the `wardrik` command can, which is everything the admin can do.
  To limit what it can do, make a token with another subject, such as `user:acme/@jon` (see
  [Organizations, roles, and tokens](/run/orgs/)), and set it in the client's environment for the
  server, with `WARDRIK_URL`:

  ```sh
  claude mcp add --scope user wardrik -e WARDRIK_URL=http://127.0.0.1:4747 \
    -e WARDRIK_TOKEN=wdk_... -- wardrik mcp serve
  ```

- If the daemon isn't running, each tool call returns an error that says to start it with
  `wardrik start`. The server keeps running, so the client doesn't need to reconnect after the
  daemon starts.

In Claude Code, run `/mcp` to check that `wardrik` is connected.

## Connect a client over HTTP

The daemon also serves the tools at `/mcp`, on the HTTP API's port. Use it for a daemon on
another host, with a token:

```sh
wardrik token create claude-code --subject user:admin
export TOKEN=wdk_...
claude mcp add --transport http wardrik http://127.0.0.1:4747/mcp \
  --header "Authorization: Bearer $TOKEN"
```

- The token is printed once. A `user:admin` token can do everything the admin can.
- To limit what the client can do, use another subject, such as `user:acme/@jon`.
- For a daemon on another host, use its [public address](/run/public-address/).

## What the tools do

- Each route of the [HTTP API](/reference/http-api/) is one tool, named after its operation with
  `_` for `.`. For example, `agent.ask` is `agent_ask` and `tokens.create` is `tokens_create`.
- A tool's arguments are the route's path parameters, query parameters and body, together.
- Each call needs the same access from the token that the call's HTTP route needs. A refused call
  returns the error to the client.
- Webhook and chat app deliveries are not tools.
- Tools that only read are marked read-only. Tools that delete are marked destructive.

Create agents with `agents_create`, which takes the owner, a name and the definition.
`agent_define` updates an agent that exists.

The server also gives the client's model short instructions: what Wardrik is, which tools to use
for agents, messages and approvals, and to search the documentation before it writes an agent
definition, a policy or a trigger. `docs_search` and `docs_read` search and read the documentation
at docs.wardrik.tech, so the model looks up the exact field names instead of guessing them.

## Limits

- The endpoint takes a bearer token. It does not offer an OAuth sign-in, so clients that need
  one, such as connectors added in a browser, cannot connect.
- Each request gets one JSON answer. Calls do not stream: `agent_events` returns one page of
  events.

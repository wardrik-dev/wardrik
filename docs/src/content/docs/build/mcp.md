---
title: Connect MCP servers
description: "Add MCP servers in config.yaml or at runtime, list their tools in an agent, and set which calls need approval."
sidebar:
  order: 1
---

Connect a Model Context Protocol (MCP) server to make its tools available to agents. Configure
a remote server with `url`, or a local process with `command`:

```yaml title="~/.config/wardrik/config.yaml"
mcp:
  linear:
    url: https://mcp.linear.app/mcp
    headers:
      authorization: Bearer ${LINEAR_TOKEN}
  notes:
    command: /usr/bin/npx
    args: [-y, "@modelcontextprotocol/server-filesystem", /srv/notes]
    only: [read_file, list_directory]
```

```sh
echo "$LINEAR_TOKEN" | wardrik vault put LINEAR_TOKEN --for header   # keeps the secret out of the file
wardrik restart
wardrik doctor                                                       # checks each server
```

List the tools in an agent file:

```yaml
tools: [linear/*, notes/*]
```

- A policy names one tool as `linear/search_issues`.
- `only` and `except` filter a server's tools, by name or glob. For example,
  `except: [delete_*]` leaves out every tool whose name starts with `delete_`.
- `headers` and `env` are deployment credentials, shared by every org that uses the server. To
  call a server as each user, set `credential`. See [Connect accounts](/build/accounts/).
- See all settings in [`config.yaml` › mcp](/reference/config/#mcp).

## Servers with many tools

Some servers have dozens of tools, and sending all their definitions with every model call uses many
tokens. If a server's tool definitions are larger than 4 KB together, the agent opens its tools when it
needs them:

1. The model sees the tool `tools_open`, which lists each of these servers. It shows the tools' names if
   the server has 300 or fewer.
2. The agent opens the tools it needs by name. It can open a whole server that has 10 tools or fewer.
   For a larger server, it can list what each tool does, or search the tools.
3. Opened tools stay open for the rest of the conversation. If Wardrik summarizes the part of the
   conversation where the agent opened a tool, the tool closes, and the agent can open it again.

Each API under [`rest`](/reference/config/#rest), Wardrik's own `ops/` tools and its `settings` tools
work the same way. Each counts as one server.

Opening a tool doesn't change what the agent may do. Policies and approvals apply to each call.

`tools_open` is read-only. If a policy asks or denies by default, allow `tools_open` by name.

Opening tools takes an extra model call. If an agent needs all of its tools in most conversations, send
them with every call instead:

```yaml
tools_on_demand: false
```

To change this for every agent, set it under [`defaults`](/reference/config/) in `config.yaml`.

## Which calls need approval

A tool the server doesn't mark read-only needs approval, unless a policy allows it:

```yaml
mcp:
  github:
    url: https://api.githubcopilot.com/mcp/
    credential: github
    gated: [create_*, merge_*, delete_*]
  runbooks:
    url: http://runbooks.internal:8080/mcp
    trusted: true
```

- `gated` lists the gated tools, `true` for all, or `false` for none.
- Without `trusted: true`, a server's results are [untrusted content](/concepts/outside-content/).
  See [Trust a server's results](#trust-a-servers-results).

See [Gated tools](/concepts/policy/#gated-tools).

## Trust a server's results

After an agent reads an MCP server's results, every gated tool call it makes needs approval. This
stops instructions hidden in the results from making changes. If only people you trust can write
what the server returns, such as your team's Notion pages, mark the server as trusted:

- For a server in `config.yaml`, set `trusted: true`.
- For a server added at runtime, use `--trusted`, or set `"trusted": true` over HTTP:

```sh
wardrik server save notion --url https://mcp.notion.com/mcp --oauth --trusted --org acme
```

- Don't trust a server that returns text from strangers, such as email or support tickets.
- A trusted server can still mark single tools whose results contain text from strangers. If a
  tool's annotations say `openWorldHint: true`, Wardrik labels that tool's results as untrusted
  content, even on a trusted server. A tool without the annotation, or with
  `openWorldHint: false`, is trusted with its server. The MCP specification treats a missing
  `openWorldHint` as `true`, but Wardrik labels a trusted server's tool only when the annotation
  is explicitly `true`, so that marking a server as trusted still trusts its other tools.
- Marking a runtime server as trusted requires the `trust` verb on `mcp_server`. The `admin` and
  `operator` roles have it. Owning a server isn't enough. See [Roles and bindings](/run/orgs/#roles-and-bindings).
- Each save replaces all of the server's settings. If you save a trusted server again without
  `--trusted`, it's no longer trusted.

## Which orgs can use a server

A server in `config.yaml` is available to the deployment's org. To make it available to other
orgs, list it under `orgs`:

```yaml
orgs:
  "*":
    mcp: [docs]          # every org
  globex:
    mcp: [globex-crm]    # globex only
```

## Servers added at runtime

An org or user can add a server for their own agents without editing `config.yaml`:

```sh
wardrik server save linear --url https://mcp.linear.app/mcp --oauth --user maria
wardrik server ls --user maria
wardrik server rm linear --user maria
```

To change a server, run `server save` again with the same name. People stay signed in while the
server signs in the same way.

Authentication:

- `--oauth`, with one `--scope` per scope: the owner signs in at the URL that `server save` prints.
- `--secret NAME`: a vault secret that the owner stored `--for header`.
- `--broker CREDENTIAL`: a credential that your [broker](/build/accounts/#a-credential-broker) gives.
- None of these flags: Wardrik calls the server without authentication.

Over HTTP:

```sh
curl -s -X PUT -H "authorization: Bearer $TOKEN" -H "content-type: application/json" \
  http://127.0.0.1:4747/v1/owners/acme%2F%40maria/servers/linear \
  -d '{"url": "https://mcp.linear.app/mcp", "auth": {"oauth": {}}}'
# {"server": "linear", "connected": false, "authorization": {"url": "https://…"}}
```

When an agent's tools list `server/*`, Wardrik uses the first server of that name it finds:

1. A server the agent's owner added.
2. A server the agent's org added.
3. A server in `config.yaml` for the agent's org.

`servers/*` includes every server added by the agent’s owner. `wardrik agent show` lists a server with
no tools yet as `missing`.

## Details

- The model sees each tool as `server__tool`, such as `linear__search_issues`.
- Models accept tool names of at most 64 characters. When a tool name is longer or contains `.`,
  the model sees a shortened name that ends with a hash of the full name. Approvals, policies and
  events show the full name.
- Many servers already start each tool name with the service's name. Set a short `prefix` to keep
  these names within 64 characters.
- A command inherits the daemon's environment, plus its `env`. The systemd service has a minimal
  `PATH`, so use the program's full path.
- In Docker, the program must be in the image. Build `FROM ghcr.io/wardrik-dev/wardrik:0.1.58`.
- `prefix`, `timeout`, `max_result_bytes` and `cost` are in [`config.yaml` › mcp](/reference/config/#mcp).
- Tools from an unavailable server cannot be called. The daemon keeps reconnecting, and waits up
  to a minute between attempts.
- A server added at runtime must be `https` at a public address, unless `allow_private_urls: true`.
- `wardrik reload` applies a change to `config.yaml`.

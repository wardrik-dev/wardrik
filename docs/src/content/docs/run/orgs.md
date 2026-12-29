---
title: Organizations, roles, and tokens
description: "Declare orgs, grant access with roles and bindings, and create tokens for users and programs."
sidebar:
  order: 6
---

API tokens identify users, agents or apps. Roles define allowed operations, and bindings grant those
roles within an organization (org). Configure both in `config.yaml`.

```yaml title="~/.config/wardrik/config.yaml"
org: acme

orgs:
  payments: {mcp: [stripe], policy: payments-limits}

roles:
  reader: {rules: [{verbs: [read, events], kinds: [agent]}]}
  operator: {rules: [{verbs: ["*"], kinds: ["*"]}]}

bindings:
  - {org: payments, role: operator, subjects: [user:payments/@ana, group:payments-eng]}
  - {org: acme, role: reader, subjects: [user:acme/@jon, agent:triage]}
```

```sh
wardrik restart
wardrik token create ana-laptop --subject user:payments/@ana --groups payments-eng --expires 30d
```

## Orgs

- `org` is the deployment's org, `default` unless set. `orgs` declares the others.
- Agents, secrets, and servers must belong to a declared organization.
- A user is `ORG/@NAME`, such as `acme/@jon`. A user owns their agents, secrets and accounts.
- `orgs.<org>` lists the `mcp` servers, `channels` and `notify` targets its agents can use. `"*"`
  applies to every org.
- `orgs.<org>.policy` applies to every agent in the org, including its users' agents. All of
  these agents share the policy's budget. See [Budgets](/concepts/budgets/).

## Roles and bindings

A role contains permission rules. Each rule specifies operations (`verbs`), resource types
(`kinds`), and optionally specific resources (`names`):

```yaml
roles:
  asker: {rules: [{verbs: [ask, read, events], kinds: [agent], names: [triage]}]}
```

- A verb is the operation name after the dot: `ask` for `agent.ask`. `"*"` matches every verb.
- Kinds are `agent`, `secret`, `ceiling`, `mcp_server`, `notify_target`, `policy`, `provider`,
  `knowledge`, `computer`, `api`, `channel`, `connection`, `deployment` and `token`.
- `names` lists agents by name, and other resources by ID.
- Creating an agent is `create` on `agent`. A rule with `names` doesn't allow it.
- Removing a secret, server, webhook, computer, API, channel, OAuth app, connection or token is `delete`. `create`
  doesn't include it.

A binding grants a role to users, groups, or agents in one organization, in `deployment`, or in
`"*"` for every org and the deployment. The `subjects` field accepts:

- `user:ORG/@NAME`: a user, such as `user:acme/@jon`.
- `group:NAME`: every token that lists the group, and every mapped member of a
  [channel](/reference/config/#channels) that lists the group in `member_groups`.
- `agent:NAME`: the agent with that name in the binding's org, when calling its tools. In
  `deployment`, the agent of that name in the deployment's own org. `"*"` can't name an agent.

A binding in `deployment` reaches the deployment's own resources: its nodes, runtime and audit,
and the servers, secrets, notify targets, computers, APIs and OAuth apps it owns. Tokens are reachable only
through a binding in `"*"`. `wardrik init` adds the following role and binding, so the assistant runs the deployment: it reads
its nodes, runtime and audit, saves its settings and model prices, reloads `config.yaml`, moves
agents, saves the servers, targets, computers, APIs, channels and OAuth apps that every org uses,
and lists secrets by name:

```yaml
roles:
  maintainer:
    rules:
      - {verbs: [nodes, runtime, audit, activity, read, save, put, delete, reload, move],
            kinds: [deployment]}
      - {verbs: [read, put], kinds: [mcp_server, notify_target, provider, computer, api,
            channel, policy, knowledge]}
      - {verbs: [read], kinds: [secret]}
bindings:
  - {org: deployment, role: maintainer, subjects: [agent:assistant]}
```

## Built-in rules

- **Owners.** A user has full access to resources they own: agents, secrets, MCP servers, webhooks,
  computers, APIs and OAuth apps. The exception is marking an MCP server as
  [trusted](/build/mcp/#trust-a-servers-results), which requires a role with the `trust` verb on
  `mcp_server`.
- **Private things.** A role in an org covers what the org owns. It doesn't cover what the org's
  people own. Only the person, agents that they own, and `admin` can reach a person's agents, secrets
  and servers. An `operator` can't. To share an agent, create it with the org as its
  owner.
- **Agents.** An agent calling its tools has only its own bindings, not its owner's.
- **Connections.** Each user manages only their own connected accounts.
- **Channels.** A chat member acts as the user that `channels.<name>.domains` or `members` maps
  the member to. The member can send messages, read, and approve or deny calls, and only on agents
  owned by the user who added the workspace. The member who started a turn can always approve the
  turn's calls.
- **Admin.** The built-in `admin` role permits all operations on all resources. It cannot be
  redefined. The CLI uses `user:admin`, which has this role across all organizations.
- **Built-in roles.** `operator` permits all operations on all resources in its binding's org.
  `workers` lets the assistant make and run the org's agents and save its settings, and
  `maintainer` lets it run the deployment. See
  [Assistant configuration](/build/assistant/#assistant-configuration). A role in `roles` with the
  same name replaces a built-in role.
- **Access errors.** Resources outside your authorized organizations return `404`. Within an
  authorized organization, an operation without permission returns `403`.

## Tokens

```sh
wardrik token create ci --subject user:acme/@ci --expires 90d
wardrik token create triage-bot --subject agent:triage     # authenticates as the agent
wardrik token create storefront --subject app:shop-customers  # acts for that org's people, and serves their agents
wardrik token ls
wardrik token revoke mzxw6ytboi
```

- The secret, which starts with `wdk_`, is printed once. Only its hash is stored.
- `--groups` takes a comma-separated list of groups for bindings to match.
- `--expires` takes `s`, `m`, `h` or `d`. Default `30d`, maximum one year.
- A revoked token is rejected immediately. Event streams and worker connections that use the
  token close within 15 seconds.
- Over HTTP, tokens are at `/v1/tokens`.

Token creation requires a binding in `"*"` for the `token` resource type. This permission allows
the caller to act as the token’s subject. Restrict it with `names` to specify which identities
the caller can create tokens for:

```yaml
roles:
  issuer: {rules: [{verbs: [create], kinds: [token], names: ["user:acme/@ci"]}]}
bindings:
  - {org: "*", role: issuer, subjects: [user:acme/@jon]}
```

- `names` lists the subjects it can create tokens for.
- Listing tokens is `read`, and revoking one is `delete` on its ID.
- Only the admin can create a token for `user:admin`.

## App tokens: act for your own users

An app token lets your app's server act for the people who use your app, with one token for all
of them. Each request names the person in the `Wardrik-User` header, by their ID in your app.

Put your app's users in an org of their own, separate from the org your team works in. An app
token can act for anyone in its org, so a separate org keeps your team's own agents and secrets
out of its reach:

```yaml title="~/.config/wardrik/config.yaml"
org: shop
orgs:
  shop: {}
  shop-customers: {}
```

```sh
wardrik token create storefront --subject app:shop-customers --expires 365d
```

Wardrik places each person's ID in the token's org. With this token, `Wardrik-User: cust_42` acts
for the user `shop-customers/@cust_42`. A person needs no setup: they exist as soon as a request
names them.

```sh
curl -s -X POST -H "authorization: Bearer $APP_TOKEN" -H "wardrik-user: cust_42" \
  -H "content-type: application/json" http://127.0.0.1:4747/v1/owners/me/agents \
  -d '{"name": "assistant-cust_42", "display_name": "Assistant", "model": "anthropic:claude-sonnet-5"}'
# {"id": "agt_01JF8X5RQ2M3V9ZK0B7Y4T6WHN", "name": "assistant-cust_42", "org": "shop-customers", "owner": "shop-customers/@cust_42"}
```

- A request acts for the person with the person's own permissions, over what they own: their
  agents, secrets, OAuth apps and connections. It can create their agents and approve their
  agents' calls.
- A request never acts with a role that a binding gives the person, and it reaches nothing that
  the person doesn't own.
- `me` names the person wherever an owner goes, so your app doesn't need to know how Wardrik
  names them.
- A request with an app token and no `Wardrik-User` header is refused with `401`, except on the
  tool workers' socket, `GET /v1/workers`. So is a request that names a person with any other kind
  of token.
- A tool worker that connects with the app token and no `Wardrik-User` header serves the agents
  of every person in the token's org, with no binding. It serves no org agent and no person in
  another org, and it can do nothing else. A call reaches the worker with the person's ID in your
  app, such as `cust_42`. See [Tool workers](/build/tool-workers/).
- The audit records each change, and each call approved or denied, under the person's name. It
  lists the app token in `assumed_by`.
- Agent names are unique in an org, so give each person's agent a name of its own, such as
  `assistant-cust_42`. Set the agent's `display_name` to the name people see, such as
  `Assistant`. Wardrik shows the display name in chats and notices, and your app reads it from
  the agent's definition.
- The customers' org can have its own policy and spending ceiling.

### Keep it safe

An app token can act for every person in its org, and its worker serves every person's agents,
so treat it like your database password:

- Keep it on your server, in your secret store. Never send it to a browser or a mobile app.
- Rotate it before it expires. Create the new token, deploy it, then revoke the old one with
  `wardrik token revoke ID`. `wardrik token ls` lists your tokens with their IDs.
- If it leaks, revoke it at once. A revoked token is refused immediately, and its event streams
  and worker connections close within 15 seconds. See [`token revoke`](/reference/cli/#tokens) and
  [Revoke a token](/reference/http-api/#revoke-a-token) over HTTP.
- To see what a token did, read the [audit log](/reference/http-api/#read-the-audit-log) with
  `wardrik audit`. Each change, approval and denial that the token made lists the token in
  `assumed_by`. The audit doesn't list the messages that the token sent.

## The `wardrik` command's token

On each start, the daemon writes a token for `user:admin` to `~/.local/share/wardrik/cli_token`,
mode `600`. Set `WARDRIK_URL` and `WARDRIK_TOKEN` to use another daemon.

To map chat members to users, see [Slack › Members](/build/slack/#members).

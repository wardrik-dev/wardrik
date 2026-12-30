---
title: "config.yaml"
description: "Daemon settings for models, integrations, access control, networking, and storage."
sidebar:
  order: 2
---

Configure the daemon in `config.yaml`. Agent-specific settings belong in [agent files](/reference/agent-files/).

```yaml
# ~/.config/wardrik/config.yaml
org: acme
base_url: https://agents.acme.example

defaults:
  model: anthropic:claude-sonnet-5
  policy: careful

roles:
  reader: {rules: [{verbs: [read, events], kinds: [agent]}]}
bindings:
  - {org: acme, role: operator, subjects: [user:acme/@ana, group:platform]}
  - {org: acme, role: reader, subjects: [agent:triage]}

mcp:
  github:
    url: https://api.githubcopilot.com/mcp/
    credential: github
    gated: [create_*]

oauth:
  providers:
    github:
      issuer: https://github.com/login/oauth
      client_id: ${GITHUB_CLIENT_ID}
      client_secret: ${GITHUB_CLIENT_SECRET}
      scopes: [repo]
      flow: device

channels:
  slack:
    type: slack
    token: ${SLACK_BOT_TOKEN}
    app_token: ${SLACK_APP_TOKEN}
    domains: {acme.com: acme}

notify:
  targets:
    ops: {channel: slack, room: "#ops"}
```

- The file is `config.yaml` in the [config directory](#directories). If it's missing, every key uses its default.
- The dashboard's [Settings](/run/dashboard/#change-settings) page changes many of these settings
  while the daemon runs. A setting in `config.yaml` wins over a saved one.
- `wardrik reload` applies a change. `wardrik doctor` validates the file without starting the daemon.
- An unknown key or invalid value prevents startup, and the error names the setting. On a reload,
  the daemon keeps running with the previous settings, and the reload reports the error.
- The keys `tools`, `tokens` and `ssh` are reserved. The daemon skips them with a warning.
- `${NAME}` resolves from the environment, then the [env file](#directories), then the deployment's vault
  secret `NAME` (`wardrik vault put NAME`). `vault`, `http` and `storage` resolve from the environment only.

## Keys

| Key | Default | Description |
| --- | --- | --- |
| `name` | `Wardrik` | the name that people see for the deployment: its MCP server's title, the name of each OAuth client it registers unless `oauth.client_name` is set, and its sign-in page's title |
| `org` | `default` | the deployment's org |
| [`orgs`](#orgs) | `{}` | additional orgs |
| [`roles`, `bindings`](#roles-and-bindings) | `{}`, `[]` | access control |
| `base_url` | the HTTP API's URL | the daemon's public URL; webhook and OAuth callback URLs are under it |
| `deployment_keys` | `true` | agents fall back to deployment API keys when their owner has none |
| `allow_private_urls` | `false` | allow MCP servers, webhooks and OAuth apps at private addresses; local use only |
| [`defaults`](#defaults) | `{}` | default values for keys a definition omits |
| [`models`](#models) | `{}` | prices, call options and the gateway for models |
| [`mcp`](#mcp) | `{}` | MCP servers |
| [`workers`](#workers) | `{}` | tool workers that your app serves at a URL |
| [`http_hosts`](#http_hosts) | `[]` | hosts that a worker's URL may reach over plain `http` |
| [`harnesses`](#harnesses) | `{}` | coding agents over ACP |
| [`computers`, `sprites`, `kubernetes`](#computers) | `{}` | computers that agents work in, and where they run |
| [`runners`](#runners) | `{}` | where the `run:` steps of workflows run |
| [`media`](#media) | none | where the images and videos that agents share are kept |
| [`services`](#services) | `{}` | HTTP services that answer tools for every agent, such as `web_search` |
| [`rest`](#rest) | `{}` | HTTP APIs, from their descriptions |
| [`checkouts`](#checkouts) | `{}` | git repositories coding agents work in |
| [`oauth`](#oauth) | sign-ins on when `base_url` is set | OAuth providers |
| [`broker`](#broker) | none | a service of your own that gives credentials |
| [`channels`](#channels) | `{}` | chat apps |
| [`notify`](#notify) | `{}` | notice targets |
| [`events`](#events) | none | a URL that receives every agent's events |
| [`workspace`](#workspace) | none | which agents can mount which workspaces |
| `brave.api_key` | none | the API key for `web_search` |
| `vault.keys` | `[]` | vault keys; default: `WARDRIK_VAULT_KEY` or a generated `vault_key` file |
| [`http`](#http) | | the HTTP API's listen address |
| [`storage`](#storage) | the node's disk | the store: Postgres or S3 |
| `deployment` | `local` | the deployment name in each event's `source` |
| `idle_timeout` | `900` | the seconds an agent stays idle before it sleeps, or `infinity` |
| `approval_timeout` | `259200` | the seconds a turn waits for a person's decision before its pending calls are rejected, or `infinity`. See [When nobody answers](/concepts/approvals/#when-nobody-answers) |
| `timezone` | `Etc/UTC` | the deployment's IANA time zone, such as `America/Los_Angeles`. Agents work in it unless an agent file sets `timezone`, triggers, workflow schedules and budgets without a `timezone` read their times in it, and the dashboard shows times in it. People can also change it on the dashboard's Settings page, with `wardrik config save`, or over HTTP |
| `retention` | `30` | days to keep events, or `infinity` |
| `triggers` | `{}` | trigger options, such as `req_options` for fetching feeds |
| [`cluster`](#cluster) | one node | the nodes that run as one |
| [`agents`](#agents) | `{}` | agent placement and idle memory settings |

## orgs

```yaml
orgs:
  "*":
    mcp: [search]
    policy: base
  payments:
    mcp: [stripe, github]
    channels: [payments-slack]
    notify: [audit]
    policy: payments-strict
```

| Key | Description |
| --- | --- |
| `mcp` | servers from [`mcp`](#mcp) available to its agents |
| `harnesses` | coding agents from [`harnesses`](#harnesses) available to its agents |
| `rest` | APIs from [`rest`](#rest) available to its agents |
| `channels` | channels from [`channels`](#channels) available to its agents |
| `notify` | targets from [`notify`](#notify) available to its agents |
| `policy` | a policy in `policies/` applied to all its agents |

- `"*"` matches every org. Its servers, channels, targets and policy apply to all orgs.
- A server, harness, API, channel or target no org lists belongs to the deployment's org.
- A channel belongs to one org, or to every org if `"*"` lists it.
- People and the assistant can also save `orgs` while Wardrik runs, with `wardrik config save` or
  over HTTP. An org that this file declares keeps what the file says.

## roles and bindings

Access control follows the Kubernetes RBAC model. Roles define permitted operations; bindings
grant roles to users, groups, or agents in an organization.

```yaml
roles:
  reader:
    rules:
      - {verbs: [read, events], kinds: [agent]}
  runbook-editor:
    rules:
      - {verbs: [define], kinds: [agent], names: [runbooks]}
bindings:
  - {org: payments, role: operator, subjects: [user:payments/@ana, group:payments-eng]}
  - {org: payments, role: reader, subjects: [agent:triage]}
  - {org: payments, role: runbook-editor, subjects: [group:sre]}
```

| Rule key | Description |
| --- | --- |
| `verbs` | the operation name after the dot (`ask` for `agent.ask`), or `"*"` |
| `kinds` | `agent`, `ceiling`, `computer`, `connection`, `deployment`, `mcp_server`, `notify_target`, `policy`, `provider`, `runner`, `secret`, `suggestion`, `token`, `workflow`, or `"*"` |
| `names` | exact resources: agents by name, other kinds by ID; default: all |

| Binding key | Description |
| --- | --- |
| `org` | the org it applies in, `deployment` for the deployment's own resources, or `"*"` for every org and the deployment |
| `role` | a role from `roles`, or a built-in role: `operator`, `workers` or `maintainer` |
| `subjects` | `user:ORG/@NAME`, `group:NAME`, or `agent:NAME` for that agent in the binding's org (in `deployment`, the deployment's own org) |

- The built-in `admin` role permits all operations on all resources. The CLI’s `user:admin` has
  this role across all organizations. The `admin` role can't be redefined.
- The built-in `operator` role permits all operations on all resource types within its binding’s
  scope, unless overridden in `roles`.
- The built-in `workers` and `maintainer` roles are the ones `wardrik init` binds the assistant to.
  See [Assistant configuration](/build/assistant/#assistant-configuration). A role in `roles` with
  the same name replaces either one.
- Only `admin` covers what other people own. See [Built-in rules](/run/orgs/#built-in-rules).
- `decide` on `suggestion` allows accepting and declining an owner's suggestions. Accepting a
  suggestion runs its steps as the person who accepts it, so that person also needs the rights to
  run each step. The built-in `workers` and `maintainer` roles can read and make suggestions, but
  can't decide them. People decide their own suggestions without a role.
- Tokens aren't in an org, so only a binding in `"*"` applies to `token`.
- `use` on `runner` allows a workflow to run its `run:` steps on that runner's machines. Runners
  belong to the deployment, so only a binding in `deployment` or `"*"` can allow `use` on a
  runner. Of the built-in roles, only `admin` and `operator` allow it.

Owners, agents, chat members and errors follow [built-in rules](/run/orgs/#built-in-rules).

## defaults

Set defaults for omitted agent settings. Accepts any [agent configuration field](/reference/agent-files/#keys),
such as `model`, `tools`, `policy`, `retries` or `compaction`.

```yaml
defaults:
  compaction: {at: 0.4, keep: 0.1}
```

- An agent's own setting replaces the default whole. An agent with `compaction: {at: 0.3}` keeps
  `keep` at its built-in `0.15`.
- `wardrik reload` applies changed defaults to every agent.
- People and the assistant can also save `defaults` while Wardrik runs, on the dashboard's Settings
  page, with `wardrik config save`, or over HTTP. A saved `notify` is a list of routes, each with
  `to` and `on`. Saving checks that each target in `to` is a notify target that the deployment
  keeps, or a channel's room.
- Wardrik can't define an agent whose route names a notify target that doesn't exist. Before you
  remove a notify target, remove it from the routes in `defaults.notify`.

## models

```yaml
models:
  prices:
    zai:glm-5.1: {input: 0.60, output: 2.20}
    zai_coding_plan:glm-5.1: {priced_as: zai:glm-5.1, markup: 0.1}
  options: {temperature: 0.2, receive_timeout: 600000}
  endpoints:
    local: {model: vllm:LFM3-1.7B, base_url: "http://localhost:9931/v1"}
    proxy: {model: openai:gpt-5-mini, base_url: "https://llm-proxy.example.com/v1", key: PROXY_API_KEY}
  gateway:
    fallbacks: {anthropic:claude-sonnet-4-5: [openai:gpt-5]}
    limits: {anthropic: {requests_per_minute: 4000, tokens_per_minute: 400000}}
```

| Key | Default | Description |
| --- | --- | --- |
| `prices` | `{}` | model prices to use instead of the catalog's, in dollars per million tokens |
| `options` | `{}` | options for every model call |
| `endpoints` | `{}` | models by name, each called at its own `base_url` |
| `gateway` | breakers only | fallbacks, limits and breakers every model call goes through; see [Model gateway](/run/model-gateway/) |

- A price takes `input`, `output`, `cache_read`, `cache_write`, or `priced_as` another model; each
  with an optional `markup`.
- To change prices without a restart, use the dashboard's [Model prices](/run/dashboard/) page or the
  [HTTP API](/reference/http-api/#model-prices). They can't change a model that `prices` names.
- `options` accepts the keys of an agent's [`model_options`](/reference/agent-files/#model_options),
  and others such as `top_k`, `seed`, `stop`, `frequency_penalty`, `presence_penalty`, `max_retries`
  and `base_url`. Timeouts are in milliseconds. Agent-level [`model_options`](/reference/agent-files/#model_options) override these defaults.
- Every agent's call to an Anthropic model asks Anthropic to cache the prompt. Anthropic then charges
  less for the instructions, tools and messages that the agent sent in the last five minutes, and more
  for the tokens that it stores. Other providers cache prompts without being asked, or don't cache.
- To turn prompt caching off, set `options: {provider_options: {anthropic: {anthropic_prompt_cache:
  false}}}`. You can't turn it off this way if some agents use another provider's models, because
  calls to that provider then fail.
- To change `options`, `endpoints` or `gateway` without a restart, save them on the dashboard's
  [Settings](/run/dashboard/#change-settings) page or with `wardrik config save`. If you change only
  `models` in `config.yaml`, `wardrik reload` applies the change without a restart.
- An endpoint takes `model`, a model spec; `base_url`, an OpenAI-compatible or provider URL; and
  optionally `key`, the name of a vault API key. An agent's `model` names an endpoint to use it.
- A call to an endpoint sends only the key that `key` names, never the provider's key. Without
  `key`, the call sends the placeholder `none`.
- Calls to an endpoint are priced as its `model`. Gateway `fallbacks` and `limits` use the
  endpoint's name as the key.

## mcp

```yaml
mcp:
  github:
    url: https://api.githubcopilot.com/mcp/
    credential: github
    only: [list_commits, get_commit]
  notes:
    command: npx
    args: [-y, notes-mcp]
    timeout: 30
```

| Key | Description |
| --- | --- |
| `url`, `headers` | a Streamable HTTP endpoint, used as given; `url` may be left out when a [broker](/build/accounts/#a-credential-broker) gives it with `credential` |
| `command`, `args`, `env` | a program run over stdio; not with `url` |
| `only`, `except` | the tools to include or exclude, by name or glob; a tool in both is excluded |
| `prefix` | the tool name prefix; default: the server's name |
| `credential` | the secret or connected account name used for each owner |
| `credential_header`, `credential_scheme` | the header and scheme that carry the credential; default `authorization` and `Bearer` |
| `credential_env` | the environment variable for a command server's credential |
| `timeout` | the longest a call may run, in seconds; default `60` |
| `max_result_bytes` | the most bytes of a result the model reads; a longer result keeps its start and end; default `131072` |
| `cost` | each call's cost, such as `{usd: 0.001}` |
| `gated` | tools that need approval: `true`, `false`, or globs; default: tools not marked read-only |
| `trusted` | `true` disables the `outside` label on the server's results |

Agents reference a server's tools as `github/*`. Orgs and users add their own with
[`wardrik server save`](/reference/cli/#mcp-servers-notify-targets-and-oauth-apps).

## workers

```yaml
workers:
  shop:
    url: https://shop.example.com/wardrik/tools
    secret: SHOP_WORKER_SECRET
    subject: app:shop-customers
```

| Key | Description |
| --- | --- |
| `url` | where your app serves its tools; `https`, or `http` at a host that [`http_hosts`](#http_hosts) allows |
| `secret` | the name of the vault secret that signs each request, not its value; a list of two names while one rotates, such as `[SHOP_NEW, SHOP_OLD]` |
| `subject` | who the worker is, in a token's subject format: `app:ORG` or `user:ORG/@NAME`; default: `app:` and the deployment's `org` |

- The daemon posts each tool call to `url` as one signed request. See
  [Tools over HTTP](/build/http-workers/).
- Seal the secret with `wardrik vault put SHOP_WORKER_SECRET --for signing_secret`.
- The worker serves the agents that a token with `subject` may serve. By default, the worker serves
  the agents of every person in the deployment's org. A `user:` subject serves the agents that a
  binding lets that user `serve`.
- Agents reference the tools as `workers/*`.
- `wardrik reload` reads `workers` again and lists each worker's tools again. You can't add a
  worker while the daemon runs any other way: the setting is in `config.yaml` alone, because the
  worker's URL and secret are trusted settings that only the file declares.
- `wardrik doctor` lists each worker's tools.

## http_hosts

```yaml
http_hosts: [tools.internal, "*.corp.example"]
```

A worker's `url` may use plain `http` without this key in three cases:

1. The host is `localhost`, or ends in `.svc` or `.cluster.local`. Services in the same Kubernetes
   cluster have names that end this way.
2. The host is a private or loopback address: `10.0.0.0/8`, `172.16.0.0/12`, `192.168.0.0/16`,
   `127.0.0.0/8`, `::1` or `fc00::/7`.
3. The host resolves only to such addresses when the daemon reads `config.yaml`.

`http_hosts` allows `http` at more hosts. Each entry is a host, such as `tools.internal`, or a
host that starts with `*.`, such as `*.corp.example`. The entry `*.corp.example` matches every
host that ends in `.corp.example` but not `corp.example` itself. Quote an entry that starts with
`*`.

You can't use `http` at any other host. The daemon refuses to start, or a reload keeps the running
configuration, with a message that names the host to add to `http_hosts`. To succeed, serve the
tools over `https`, or add the host.

The setting has three entry points:

- In `config.yaml`, the `http_hosts` key.
- In Elixir, the `:http_hosts` option of `Wardrik.start_link/1`, a list of the same patterns.
- While the daemon runs, edit `config.yaml` and run `wardrik reload`. A changed `config.yaml`
  restarts what runs, and the new list applies from then on.

## harnesses

```yaml
harnesses:
  claude:
    command: claude-agent-acp
    env: {ANTHROPIC_API_KEY: "${ANTHROPIC_API_KEY}"}
    meta: {claudeCode: {options: {settingSources: []}}}
    options: {mode: default}
    context: [CLAUDE.md, AGENTS.md]
    timeout: 1800
```

| Key | Description |
| --- | --- |
| `command`, `args` | the coding agent, run over stdio in each worktree |
| `env` | environment variables; the coding agent also gets `HOME`, `PATH` and a few other basic variables |
| `meta` | sent as `_meta` when a session starts |
| `options` | session config options by category or ID, such as `{mode: default, model: opus}` |
| `instructions` | text added to every session's instructions |
| `context` | files in the repository added to the instructions, when present |
| `description` | what the calling model reads about the tool |
| `timeout` | the longest a call may run, in seconds; default `1800` |
| `idle` | the seconds the coding agent keeps running with no call; default `900` |

Each harness is a tool of the same name. Each request from the coding agent is a call named by
its ACP kind, such as `claude/execute`. See [Connect coding agents](/build/harnesses/).

## checkouts

```yaml
checkouts:
  demo: ~/acp-demo
  core: {path: ~/src/core, base: origin/main, fetch: true}
```

| Key | Description |
| --- | --- |
| `path` | the repository; a path alone is `{path: ...}` |
| `base` | the ref that new branches start from and that sweeps compare with; default `HEAD` |
| `fetch` | `true` runs `git fetch` before each new branch and each sweep; default `false` |

Worktrees go in `worktrees/` in `WARDRIK_DATA_HOME`. A daily sweep removes each worktree whose
commits are all in `base`.

A harness works without checkouts. A call that names no checkout works in a scratch directory in
`worktrees/`. The sweep removes a scratch directory a week after its last call.

## computers

```yaml
sprites: {token: "${SPRITES_TOKEN}"}
computers:
  app:
    image: node:24-bookworm
    setup: ["npm install -g pnpm"]
    cpus: 4
    memory_gb: 8
    network: [github.com, registry.npmjs.org]
    secrets: {GH_TOKEN: {credential: github}}
```

| `computers` key | Description |
| --- | --- |
| `image` | required; the container image that a computer starts from, with a tag |
| `setup` | shell commands that prepare the computer, in order |
| `directory` | the absolute path that commands run in; default `/workspace` |
| `cpus`, `memory_gb` | the computer's size; default `2` and `4` |
| `network` | the domains that the computer can reach; default: every domain |
| `secrets` | environment variables for each command, from `{credential: NAME}` or `{key: NAME}` |

| `sprites` key | Description |
| --- | --- |
| `token` | the access token; default: the deployment's secret `SPRITES_TOKEN`, sealed `--for api_key` |
| `prefix` | how the names of this deployment's computers start; default `wardrik` |
| `base_url` | the URL of the Sprites API, such as a proxy of your own |
| `registries` | private registries that images come from. Each entry maps a registry's host to the deployment's secret that holds its login, `USER:TOKEN`, such as `{ghcr.io: GHCR_LOGIN}`. Docker Hub's host is `docker.io`. |

To run computers as pods in a Kubernetes cluster instead, set `kubernetes`. Then `sprites` is
passed over.

```yaml
kubernetes: {namespace: computers, pull_secrets: [ghcr-login]}
```

| `kubernetes` key | Description |
| --- | --- |
| `kubeconfig` | the path of a kubeconfig file; default: the service account of the daemon's pod |
| `context` | the kubeconfig's context; default: its current context |
| `namespace` | the namespace that computers' pods run in; default `default` |
| `pull_secrets` | Secrets in the namespace, of type `kubernetes.io/dockerconfigjson`, that log in to private registries |
| `prefix` | how the names of this deployment's pods start; default `wardrik` |

See [Run computers on Kubernetes](/build/computers/#run-computers-on-kubernetes) for the Role that
the daemon needs and what works differently.

Agents reference a computer by its name in `tools`, such as `tools: [app]`. Orgs and users add their
own with [`wardrik computer save`](/reference/cli/#computers). See [Give agents
computers](/build/computers/).

One computer is built in: `linux`, which can build and check most projects from scratch. An entry
named `linux` in `computers` replaces it. See
[Use the built-in computer](/build/computers/#use-the-built-in-computer).

## runners

```yaml
runners:
  app: {computer: app}
  here: {local: true}
```

A workflow job's `runs-on` names a runner, and the job's `run:` steps run on it. Each runner has
exactly one of these keys:

| `runners` key | Description |
| --- | --- |
| `computer` | the name of a computer in [`computers`](#computers). Each workflow run gets a new computer with that computer's settings, and Wardrik deletes the computer when the run ends. |
| `local` | `true` runs the steps as commands on the daemon's machine. The commands run as the user that the daemon runs as. Each workflow run gets a new directory in `runs/` in `WARDRIK_DATA_HOME`, and Wardrik deletes the directory when the run ends. |

A local runner can do anything that the daemon's user can do. Declare one only when everyone who
can write workflows may run commands as that user.

Runners belong to the deployment. Of the built-in roles, only `admin` and `operator` allow `use`
on a runner. To let another role use a runner, bind the role in `deployment`. See
[roles and bindings](#roles-and-bindings).

## media

```yaml
media:
  bucket: acme-media
  endpoint: https://account.r2.cloudflarestorage.com
  public_url: https://media.acme.example
```

With `media`, agents that have a computer can share images and videos. Use a bucket or a service, not
both. See [Let agents share screenshots and videos](/build/computers/#let-agents-share-screenshots-and-videos).

| Key for a bucket | Description |
| --- | --- |
| `bucket` | required; the S3 bucket's name |
| `endpoint` | required; the URL of the S3 API |
| `public_url` | required; the URL where anyone can read the bucket's files |
| `region` | the bucket's region; default `auto` |
| `prefix` | the folder in the bucket; default `wardrik-media` |
| `keep_days` | the days to keep each file; default `30` |
| `access_key_id`, `secret_access_key` | the access key; default: the deployment's secrets `MEDIA_ACCESS_KEY_ID` and `MEDIA_SECRET_ACCESS_KEY`, sealed `--for api_key` |

| Key for a service | Description |
| --- | --- |
| `url` | required; the URL of a service that gives out upload links |
| `token` | the bearer token; default: the deployment's secret `MEDIA_TOKEN`, sealed `--for api_key` |

You can also save `media`, without its keys, while the daemon runs. See
[Change settings](/run/dashboard/#change-settings). To write a service, see
[Run your own upload service](/build/computers/#run-your-own-upload-service).

## services

```yaml
services:
  web_search:
    url: https://search.acme.example
    bearer_token: SEARCH_TOKEN
```

`services` names HTTP services that answer tools for every agent of the deployment. Each service has the
name of the tool that it answers, which is the name in an agent's `tools`.
The daemon calls these services. It doesn't start them. To write one, see
[Give agents web search](/build/web-search/#use-your-own-service).

| Service | What it does |
| --- | --- |
| `web_search` | searches the web |

| Key | Description |
| --- | --- |
| `url` | required; the service's address |
| `bearer_token` | required; the name of the deployment's secret that holds the service's token, sealed with `wardrik vault put SEARCH_TOKEN --for api_key`. The name has only capital letters, digits and underscores |

If `services.web_search` is set, every search goes to the service, and no agent uses a `BRAVE_API_KEY`. You can
also save `services` while the daemon runs. See [Change settings](/run/dashboard/#change-settings).

The daemon sends each search to `url` in a `POST` request, with the token in the `authorization` header
in the form `Bearer TOKEN`:

```json
{"query": "elixir release", "count": 10, "max_tokens": 4096, "published_from": "2026-01-01", "published_to": "2026-06-30"}
```

| Field | Description |
| --- | --- |
| `query` | what to search for; always there |
| `count` | how many results to consider, from 1 to 50; always there |
| `max_tokens` | about how many tokens the answer may take, from 1,024 to 32,768; always there |
| `published_from`, `published_to` | the first and last dates that the pages were published on; both are there when the agent asks for a period |

The service answers `200` with the pages that it found. Only `url` is required in each result:

```json
{"results": [{"url": "https://elixir-lang.org/blog/", "title": "Blog", "snippets": ["..."], "age": "October 1, 2026"}]}
```

To refuse a search, the service answers another status, with the reason in `error`. The agent reads the
reason. After a `429` or a `5xx`, the daemon tries the search again.

## rest

```yaml
rest:
  ga4:
    discovery: https://analyticsdata.googleapis.com/$discovery/rest?version=v1beta
    base_url: https://analyticsdata.googleapis.com/
    auth: {oauth2: {credential: google}}
    only: [properties_runReport, properties_getMetadata]
    read_only: [properties_runReport]
  github:
    openapi: https://raw.githubusercontent.com/github/rest-api-description/main/descriptions/api.github.com/api.github.com.json
    base_url: https://api.github.com
    schemes: {token: bearer}
    auth: {token: {credential: github}}
    only: [issues_*, pulls_list]
```

| Key | Description |
| --- | --- |
| `discovery` | a Google Discovery document: its URL, or its path from the config directory |
| `openapi` | an OpenAPI 3 document, in JSON or YAML: its URL, or its path from the config directory; an API has `discovery` or `openapi` |
| `base_url` | the URL that calls go to; Wardrik sends secrets only to this URL |
| `auth` | a source for each scheme the description names: `{credential: NAME}` or `{key: NAME}` |
| `headers` | headers every call sends, each a source or a string |
| `schemes` | extra schemes that the description doesn't name, each `bearer`, `{header: NAME}` or `{query: NAME}`. Every operation sends them before its own schemes, and `auth` gives each one a source |
| `argument_headers` | headers that each tool takes as optional arguments, each with a description, such as `{login-customer-id: The manager account's ID}` |
| `only` | the operations to offer, by name or glob; default: every operation Wardrik can sign in to |
| `read_only` | operations that change nothing, beyond `GET`s |
| `idempotent` | operations safe to repeat, beyond `GET`, `PUT` and `DELETE` |
| `timeout` | the longest a call may run, in seconds; default `30` |
| `max_result_bytes` | the most bytes of an answer's JSON that the model reads; a longer answer keeps its start and end; default `131072` |
| `max_schema_bytes` | the JSON size that each tool's schema is cut to where possible. Deeper objects are replaced by their names, and the tool `NAME__describe` returns their fields; default `16384` |
| `trusted` | `true` disables the `outside` label on the API's results |

Each API is a tool group of the same name: an agent file lists `tools: [ga4]` and gets one tool
per operation, such as `ga4__properties_runReport`. If an API's tool definitions are larger than 4 KB
together, the agent [opens the tools it needs](/build/mcp/#servers-with-many-tools), so you can offer a
whole API. Use `only` to limit what agents can do with it.

The APIs here belong to the deployment, and change only when Wardrik restarts. To save an API while
Wardrik runs, for an org or a person, see [Give agents HTTP APIs](/build/apis/).

- `{credential: NAME}` is the signed-in account of the person the agent acts for, from the
  [`oauth`](#oauth) provider `NAME` or an app added for it. The call waits until the person signs in.
- `{key: NAME}` is a key in the vault, sealed with `wardrik vault put NAME --for api_key` for the
  agent's owner, its org or the deployment.
- Operations that aren't read-only need approval unless a policy allows them.
- When Wardrik can't read a description, it logs the error and tries again each minute. Until
  then, the API offers no tools.

## oauth

```yaml
oauth:
  client_name: Acme agents
  providers:
    github:
      issuer: https://github.com/login/oauth
      client_id: ${GITHUB_CLIENT_ID}
      client_secret: ${GITHUB_CLIENT_SECRET}
      scopes: [repo]
      flow: device
```

- A provider's name is the credential name it supplies.
- Provider keys: `issuer`, `resource`, `authorization_endpoint`, `token_endpoint`, `client_id`,
  `client_secret`, `client_auth` (`post` or `basic`), `scopes`, `flow` (`browser` or `device`) and
  `authorization_params`.
- With `oauth` or `base_url` set, people can sign in to MCP servers and APIs, and orgs and users can
  add their own OAuth apps, even without `providers`. A deployment with a `base_url` needs no `oauth`
  section for that.
- Browser sign-ins redirect to `{base_url}/oauth/callback`.
- `client_name` is the name that a service shows for each client the deployment registers. It's
  `name` unless set.

## broker

```yaml
broker:
  url: https://broker.internal/credentials
  secret: ${BROKER_SECRET}
  credentials: [gmail, github]
```

- `credentials` lists the credentials the broker gives, by name or glob, such as `team-*`. The
  vault gives the rest.
- `secret` signs requests in both directions with a Standard Webhooks signature. Use a `whsec_`
  secret or any string.
- `wardrik broker connect URL` writes this section for a broker that serves a link. See
  [Link to a broker](/build/accounts/#link-to-a-broker).
- If the broker lists MCP servers, the daemon saves them as the deployment's servers. See
  [Servers the broker lists](/build/accounts/#servers-the-broker-lists).
- See [A credential broker](/build/accounts/#a-credential-broker).

## channels

```yaml
channels:
  slack:
    type: slack
    token: ${SLACK_BOT_TOKEN}
    app_token: ${SLACK_APP_TOKEN}
    domains: {acme.com: acme}
    members: {U0G9QF9C6: user:acme/@jon}
```

| Key | Description |
| --- | --- |
| `type` | required; `slack`, `discord` or `telegram` |
| `token` | the bot token; required for Discord and Telegram. Without it, a Slack channel stores one token per workspace in the vault |
| `signing_secret` | verifies Slack's requests at `/v1/channels/NAME/`. On a Discord or Telegram channel, verifies the events that a relay sends to `/v1/channels/NAME/events`, in place of asking the chat app for them |
| `app_token` | an app-level token, to receive events over Socket Mode instead of at `/v1/channels/NAME/` |
| `client_id`, `client_secret`, `redirect_uri` | for a Slack app installed in many workspaces |
| `domains` | maps email domains to orgs; the member `ana@acme.com` acts as `user:acme/@ana` |
| `members` | maps member IDs to users; takes precedence over `domains` |
| `member_groups` | the groups that every member mapped to a user is in, for [bindings](#roles-and-bindings) to match; `[team]` gives each member the roles of `group:team`; none unless set |
| `direct` | who answers direct messages to the app: `{agent: NAME, per: member}` for an agent per member, made from the agent `NAME`, or an agent's name for one agent that everyone shares; none unless set |
| `offering`, `deciding` | the messages shown in a room with no agent, and to a member who can't approve a call |
| `joining` | the message shown to a member that `members` and `domains` don't map, such as where to link their account; unless set, it says to ask an admin |
| `reasoning` | whether a thread shows the model's reasoning while the agent works; `true` unless set |
| `prompts` | the prompts suggested when a member starts a conversation with the app, for example when Slack's Messages tab opens. Slack shows the first four. Default: Wardrik's own prompts; `[]` for none |
| `message_content` | Discord only: whether the bot reads the text of every message, which needs **Message Content Intent** on the bot; `true` unless set |
| `api_url` | Discord and Telegram only: where the bot calls the chat app's API; `https://discord.com/api/v10` or `https://api.telegram.org` unless set. A relay that serves the API sets it, with `signing_secret` |

- A channel's name is lower-case letters, digits and `-`. `shell`, `ssh`, `terminal` and `oauth` are reserved.
- Members without a `domains` or `members` mapping receive an access-denied message.
- An agent is available in a channel if its definition's [`channels`](/reference/agent-files/#keys) lists it.

The channels here change only when Wardrik restarts. To save a chat app while Wardrik runs, for an
org or the deployment, see [Save a Slack app while Wardrik runs](/build/slack/#save-a-slack-app-while-wardrik-runs).

See [Slack](/build/slack/), [Discord](/build/discord/) and [Telegram](/build/telegram/).

## notify

```yaml
notify:
  retries: {attempts: 5, max_wait: 30000}
  targets:
    ops: {channel: slack, room: "#ops"}
    audit: {webhook: {url: https://hooks.example.com/wardrik, secret: "${WEBHOOK_SECRET}"}}
    assistant: {agent: assistant}
```

- A target is a room (`channel`, `room`), a `webhook` (`url`, `secret`), or an `agent`.
- An `agent` target is the agent of that name in the notifying agent's org. The notice goes to its
  main conversation, or to the conversation that `conversation` names.
- A target name can't contain `:`.
- `retries` sets how a failed notice is retried; default `{attempts: 3, max_wait: 10000}`.
- Orgs and users add their own webhooks and rooms over the [HTTP API](/reference/http-api/#save-a-notify-target).

## events

```yaml
events:
  url: https://example.com/wardrik/events
  types: [wardrik.run.completed, wardrik.run.interrupted]
```

The daemon posts each agent's [events](/reference/events/), and the changes in the audit log, to
`url` about a second after they happen. People can also save `events` while Wardrik runs. See
[Receive events at a URL](/reference/events/#receive-events-at-a-url).

| Key | Default | Description |
| --- | --- | --- |
| `url` | required | the URL that receives the events |
| `secret` | the deployment's secret `EVENTS_SECRET` | signs each request. Without it, the daemon reads `EVENTS_SECRET` for each request, so a new one works at once |
| `types` | every stored event | the event types to send |

## workspace

```yaml
workspace:
  shared:
    agent:runbooks:
      read: [agent:triage, agent:oncall]
      write: [agent:ops]
```

`shared` lists the agents whose workspaces can be mounted, each with the agents allowed to `read`
and `write` it. Write each agent as `agent:NAME`. The name refers to an agent in the mounting agent's org.
People and the assistant can also save `workspace.shared` while Wardrik runs, with
`wardrik config save` or over HTTP. An agent that this file lists keeps what the file says.

## http

| Key | Default | Description |
| --- | --- | --- |
| `port` | `4747` | the port |
| `ip` | `127.0.0.1` | the listen address: `0.0.0.0` listens on every IPv4 address, and `::` on every IPv6 address; default: `WARDRIK_HTTP_IP` |
| `trusted_workers` | `true` | `false` labels every tool worker result `outside`; if `true`, only the results of tools that declare open world, and results that a tool labels itself, are labelled |

## web

| Key | Default | Description |
| --- | --- | --- |
| `enabled` | `true` | `false` turns off the [dashboard](/run/dashboard/) at `/web` |
| `session_days` | `30` | how many days a sign-in lasts; a page loaded with less than half the time left renews the sign-in |

## storage

```yaml
storage:
  postgres:
    url: postgres://wardrik:${PGPASSWORD}@db.internal:5432/wardrik
# or
storage:
  s3:
    bucket: wardrik
    endpoint: https://<account>.r2.cloudflarestorage.com
    region: auto
    access_key_id: ${S3_ACCESS_KEY_ID}
    secret_access_key: ${S3_SECRET_ACCESS_KEY}
```

| `s3` key | Default | Meaning |
| --- | --- | --- |
| `bucket` | required | the bucket, which must exist |
| `endpoint` | required | the service's URL; requests are path-style |
| `access_key_id`, `secret_access_key` | required | the key |
| `region` | `us-east-1` | the service's name for the region |
| `session_token` | none | for temporary credentials |
| `prefix` | `wardrik` | the object key prefix within the bucket |
| `headers` | `{}` | headers sent with every request |

Configure either `postgres` or `s3`. Without `storage`, the store is on disk in `WARDRIK_DATA_DIR`.
See [Storage](/run/storage/).

## cluster

```yaml
cluster:
  nodes: [a, b, c]
```

| Key | Description |
| --- | --- |
| `nodes` | short names for nodes on one machine, or full names, one per machine |
| `dns` | a name whose A and AAAA records are the nodes; each node is named `wardrik@ADDRESS` |
| `size` | the number of nodes, with `dns` |

The daemon reads `cluster` when it starts. See [Run a cluster](/run/cluster/).

## agents

```yaml
agents:
  max: 10000
  max_per_node: 5000
  max_memory: 85
  max_cpu: 90
  hibernate_after: 60
```

| Key | Default | Description |
| --- | --- | --- |
| `max` | none | the most agents the deployment can define, awake or asleep |
| `max_per_node` | none | the most agents and conversations a node runs |
| `max_memory` | `85` | percent of the machine's memory above which a node takes no new agents; memory the system can reclaim, such as its file cache, counts as free; `100` turns it off |
| `max_cpu` | none | percent of the machine's CPU above which a node takes no new agents |
| `hibernate_after` | `15` | the seconds an agent stays idle before Wardrik shrinks its memory use |

When every node is at a limit, a message to an agent that isn't running returns `503` and says why.
An agent that sleeps after its `idle_timeout` makes room for another.

You can't define a new agent when the deployment already has `max` agents. The request returns
`403` and says so. To define the agent, forget an agent you don't need, or raise `max`.

- Defining an agent that already exists always works, even at the limit.
- An agent file beyond the limit isn't loaded, and `wardrik reload` lists it as a problem.
- Lowering `max` below the number of agents removes no agent. Only new agents are refused.
- Agents defined at the same moment on different nodes can go past `max` by a few.

New agents start on the node with the most available capacity. See
[Spread agents](/run/cluster/#spread-agents).

## Directories

| Variable | Default | Contents |
| --- | --- | --- |
| `WARDRIK_CONFIG_DIR` | `~/.config/wardrik` | `config.yaml`, `agents/`, `policies/`, `workflows/` |
| `WARDRIK_DATA_DIR` | `~/.local/share/wardrik/store` | the store |
| `WARDRIK_DATA_HOME` | `~/.local/share/wardrik` | `vault_key`, `cli_token`, `worktrees/`, `runs/` |
| `WARDRIK_STATE_DIR` | `~/.local/state/wardrik` | logs |
| `WARDRIK_ENV_FILE` | `env` in the config directory | extra environment variables |
| `WARDRIK_NODE` | none | which node of a [cluster](/run/cluster/) this is |

The daemon also reads the standard OpenTelemetry variables, such as `OTEL_EXPORTER_OTLP_ENDPOINT`,
to export traces and logs. See [Export telemetry](/run/opentelemetry/).

The defaults follow `XDG_CONFIG_HOME`, `XDG_DATA_HOME` and `XDG_STATE_HOME`.

```sh
# ~/.config/wardrik/env
ANTHROPIC_API_KEY=sk-ant-...
export SLACK_BOT_TOKEN="xoxb-..."
```

## Password

| Variable | Contents |
| --- | --- |
| `WARDRIK_PASSWORD` | the admin's password, for `http://admin:PASSWORD@HOST:4747` |
| `WARDRIK_PASSWORD_FILE` | a file that holds the password, such as a Docker secret; set one of the two |

- The daemon reads the variable only when its store has no password. To change the password, run
  [`wardrik password`](/reference/cli/#tokens).
- Whoever has the password can do everything that the admin can.
- A password can't start with `wdk_`, because tokens do. In a URL, percent-encode characters such as
  `@` and `/`, or use only letters and digits.

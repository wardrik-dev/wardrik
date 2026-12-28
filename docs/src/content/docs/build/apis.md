---
title: Give agents HTTP APIs
description: "Save an HTTP API from its OpenAPI or Discovery description, so that each of its operations is a tool."
sidebar:
  order: 4
---

An agent can call any HTTP API that has an OpenAPI 3 description or a Google Discovery document.
Each operation in the description becomes a tool. You save the API while Wardrik runs, and agents
get its tools from their next turn.

## Save an API

```sh
wardrik api save github \
  --openapi https://raw.githubusercontent.com/github/rest-api-description/main/descriptions/api.github.com/api.github.com.json \
  --base-url https://api.github.com \
  --scheme token=bearer --credential token=github \
  --only 'issues_*' --only pulls_list
```

You can also save APIs on the dashboard's APIs page, over the [HTTP API](/reference/http-api/#apis),
or by asking the [assistant](/build/assistant/).

Add the API's name to the agent's `tools`:

```yaml title="~/.config/wardrik/agents/triage.md"
---
tools: [github]
---
You sort new issues and label them.
```

The agent gets one tool for each operation, named after the API, such as `github__issues_list`. If
the tools are large, the agent [opens the ones it needs](/build/mcp/#servers-with-many-tools).

- `--base-url` is where calls go. Wardrik sends secrets only to this URL.
- `--only` limits the operations that agents get, by name or with `*`. Without it, agents get every
  operation that Wardrik can sign in to.
- An operation that isn't read-only needs a person's approval, unless a policy allows it. `GET`
  operations are read-only. Use `--read-only` to mark others.
- The description must be at a URL. A file path works only in [`config.yaml`](/reference/config/#rest).
- The HTTP API also takes the options that the command doesn't, such as `headers` and `timeout`.

## Sign in

The description names the API's security schemes, and you say where each one's token comes from.
If the description names none, add one with `--scheme`, such as `--scheme token=bearer`,
`--scheme key=header:X-API-Key` or `--scheme key=query:api_key`.

- `--credential SCHEME=APP` uses the token of the person that the agent works for, from the
  [OAuth app](/build/accounts/) `APP`. Until the person connects their account, the call waits for
  them.
- `--key SCHEME=SECRET` uses a secret that the API's owner sealed with
  `wardrik vault put SECRET --for api_key`. Every agent that uses the API gets the owner's key,
  whoever the agent works for.

Wardrik checks both when you save the API: the owner must hold the key, and the OAuth app must
exist.

## When Wardrik reads the description

- Wardrik reads the description when you save the API. If it can't read it, the API isn't saved,
  and the command says why.
- To pick up a changed description, save the API again. Wardrik never reads it again on a timer.
- After Wardrik restarts, each node reads the description the first time an agent uses the API. If
  it can't, the agent gets none of the API's tools, and Wardrik tries again when an agent uses the
  API a minute or more later.
- Wardrik keeps one copy of each description in memory, however many owners save it with the same
  options.
- An API that takes more than 20 MB of memory once read is refused. GitHub's whole description takes
  about 6 MB. Use `--only` to keep fewer operations.

## Change or remove an API

When you save an API again, agents use the new version from their next turn. You can't remove an API
while an agent lists it in `tools`:

```sh
wardrik api rm github
```

`wardrik doctor` can't see saved APIs. If a file in `agents/` lists one, the check says that there is
no such tool, but the agent works.

---
title: Shared knowledge
description: "Give every agent the same conventions and documents, and connect the knowledge base you already have."
sidebar:
  order: 8
---

Write down what every agent should know once, and each agent gets it without any change to its
definition.

```sh
wardrik knowledge put AGENTS.md ./conventions.md
wardrik knowledge put refunds.md ./refunds.md
wardrik ask support "How long do refunds take?"
```

- `AGENTS.md` holds your conventions, such as how you write and what needs approval. Agents read it
  before every turn, so it can be at most 4 KiB. Put the details in other files.
- Agents search the other files with `knowledge_search`, and read one with `knowledge_read`. Both
  tools are read-only, and an agent doesn't need `files` to have them.
- A change reaches each agent on its next turn.

You can also edit these files on the dashboard's Knowledge page, or over
[HTTP](/reference/http-api/#knowledge). To keep them in git, run `wardrik knowledge sync DIR`.

## Who gets what

Each file belongs to an owner. An agent gets the files of:

1. its owner, when the owner is a person;
2. its org;
3. `deployment`, which every agent in every org gets.

The `knowledge` commands use the deployment's org, unless you pass `--org ORG` or `--user USER`. To
share a file with every org, pass `--org deployment`.

## Connect a knowledge base

Agents can search a knowledge base that you already have, such as a wiki, through its
[MCP server](/build/mcp/). Set `knowledge: true` on the server:

```yaml title="~/.config/wardrik/config.yaml"
mcp:
  wiki:
    url: https://wiki.example.com/mcp
    knowledge: true
    trusted: true
```

- Every agent that can use the server gets one tool, `knowledge_open`, which names the sources. It
  lists what each tool of a source does, in one line. The agent then opens only the tools it needs, and
  can call them for the rest of the conversation. The other tools aren't sent to the model, so a source
  can have many tools without costing many tokens.
- The agent can't open tools that change things, or tools that the server doesn't mark read-only. To
  give those to an agent, list them in its `tools`.
- Policies and approvals apply to each tool by its own name, such as `wiki/search`.
- If Wardrik summarizes the part of the conversation where the agent opened a tool, the tool closes.
  The agent can open it again.
- Wardrik doesn't copy the knowledge base. Agents search it when they need it.
- Without `trusted: true`, what agents read there is
  [untrusted content](/concepts/outside-content/), so their next gated call needs approval. Set it
  only if you trust everyone who can edit the knowledge base.

For a server added at runtime, use `wardrik server save NAME --url URL --knowledge`.

## Let an agent edit it

An agent can write shared files if its `tools` list `ops/knowledge.put` and a role lets it:

```yaml title="~/.config/wardrik/config.yaml"
roles:
  librarian:
    rules:
      - {verbs: [read, put], kinds: [knowledge]}
bindings:
  - {org: acme, role: librarian, subjects: [agent:librarian]}
```

- The [assistant](/build/assistant/) that `wardrik init` sets up can do this.
- `ops/knowledge.put` is a [gated tool](/concepts/policy/#gated-tools), so it needs approval unless a
  policy allows it.
- If the agent had read untrusted content, the file is labeled `outside`, and so is every turn that
  reads it. For `AGENTS.md`, that is every turn of every agent that gets it. To remove the label,
  check the file and save it yourself.

## Turn it off for an agent

```yaml
knowledge: false
```

The agent then gets no shared files, and it can't open knowledge sources.

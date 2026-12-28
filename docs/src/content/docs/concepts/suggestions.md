---
title: Suggestions
description: "Agents suggest new ways to help, such as a workflow or a new worker. A person accepts a suggestion, which runs its steps, or declines it with a note."
sidebar:
  order: 4
---

Agents notice patterns in their work. When an agent sees a way to help more, it makes a
suggestion: a new worker, a workflow, an account to connect, or a change to its own work. A person
accepts the suggestion or declines it. Nothing in a suggestion runs until a person accepts it.

```sh
wardrik suggestion ls
wardrik suggestion show invoice-total
wardrik suggestion accept invoice-total
wardrik suggestion decline newsletter-digest --note "I read newsletters myself on Sundays."
```

You can also accept and decline suggestions on the dashboard's Approvals page, or over HTTP. See
[Suggestions](/reference/http-api/#suggestions) in the HTTP API reference.

## What a suggestion holds

- A title: the idea, in one sentence.
- A reason: why the idea would help, with the evidence from the agent's work.
- Steps: what accepting the suggestion runs. Each step is an operation and its input, such as
  `workflows.put` with a workflow, or `agents.create` with a new agent.

## How suggestions are made

Every agent has the tool `suggest`. An agent suggests to the person or org that it works for.

- The assistant gives each worker it sets up a weekly trigger named `review`. In each review, the
  worker looks back over its work and makes a suggestion if it sees one worth making.
- The assistant looks across the whole deployment in its checks, and suggests the change that
  would help most. On a deployment without workers, it suggests a first worker.
- If a step's input is wrong, `suggest` returns the operation's input schema, and the agent tries
  again.
- Each agent can have 3 open suggestions for an owner. When it has 3, it waits until a person
  accepts or declines one.

## Accepting and declining

- Accepting a suggestion runs its steps in order, acting as you. In a step's input, the owner `me`
  is the owner that the suggestion was made to: you, or your org.
- Before any step runs, Wardrik checks that you may run every step. If you may not run one step,
  no step runs, and the suggestion stays open.
- If a step fails, the steps after it don't run, and the steps before it stay done. The suggestion
  is marked `failed`, with the reason.
- Declining keeps your note. No agent can make a suggestion with the same name again, and an agent
  that tries gets your note back.
- Each decision is recorded in the audit log as `wardrik.suggestion.decided`.

## Who decides

People decide their own suggestions. For an org's suggestions, a role needs `decide` on the
`suggestion` kind. The built-in `workers` and `maintainer` roles can read and make suggestions, but
can't decide them. See [roles and bindings](/reference/config/#roles-and-bindings).

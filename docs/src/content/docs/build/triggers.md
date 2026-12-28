---
title: Trigger an agent
description: Send an agent a message on a schedule, once at a set time, when a feed has new entries, or when a service sends a webhook.
sidebar:
  order: 5
---

Start agent tasks on a schedule, once at a set time, when an RSS or Atom feed changes, or when a
webhook arrives.
Define triggers in the agent file:

```yaml title="~/.config/wardrik/agents/triage.md"
---
tools: [linear/*]
triggers:
  - name: sweep
    every: 30m
    prompt: Check the incident queue, and say what is new.
  - name: digest
    every: "0 17 * * 1-5"
    timezone: Europe/Berlin
    prompt: Write up what happened today.
---
You watch the incident queue.
```

```sh
wardrik reload
wardrik trigger ls triage
```

```text
TRIGGER  RUNS                  NEXT       ASKS
digest   every 0 17 * * 1-5    in 3h 12m  Write up what happened today.
sweep    every 30m             in 29m     Check the incident queue, and say what is new.
```

Trigger messages are added to the agent’s conversation history. To start each run with no
history, see [Start each run with no history](#start-each-run-with-no-history). See all settings in
[Agent files](/reference/agent-files/#triggers).

## On a schedule

```yaml
every: "*/15 * * * *"    # cron, quoted; in the agent's time zone unless timezone is set
every: "@daily"          # also @hourly, @weekly, @monthly, @yearly
every: 2h                # an interval: s, m, h or d, at least a minute
```

- If the agent is busy when a run is due, the run is skipped. Runs missed while the daemon was
  down run once when it starts. `overlap`, `missed` and `jitter` change this behaviour. See [triggers](/reference/agent-files/#triggers).
- By default, if the previous turn is still waiting for approval, the next scheduled run
  cancels it and starts a new turn. Set `overlap: skip` to preserve the pending turn.

## Once, at a set time

```yaml
triggers:
  - name: launch
    at: "2026-11-17T09:00"
    timezone: America/Los_Angeles
    prompt: Publish the post in drafts/launch.md.
```

- Wardrik reads `at` in `timezone`. Without `timezone`, Wardrik reads `at` in the agent's time
  zone: the agent file's `timezone`, or the deployment's `timezone` in `config.yaml`. To give an
  exact moment instead, give `at` an offset, such as `2026-11-17T17:00:00Z`, and no `timezone`.
- If the deployment's or the agent's time zone changes, each trigger without a `timezone` moves to
  the new zone.
- The trigger runs once, and then Wardrik removes it from the agent.
- If the agent is busy, the run waits until the agent is free. A run missed while the daemon was
  down runs when the daemon starts. Set `missed: skip` to drop it.
- Wardrik refuses an `at` time that has already passed.
- With `self/*`, an agent can schedule its own follow-ups with `self_schedule`. Each message tells
  the model when it was sent, so the model can work out a time like "Tuesday at 9".

## When a feed has new entries

```yaml
triggers:
  - name: news
    every: 6h
    feed:
      - https://github.blog/changelog/feed/
      - https://hnrss.org/newest?q=postgres
    prompt: Summarise each new entry in one line in NOTES.md.
```

- When a feed has new entries, Wardrik appends them to the prompt and sends a message to the agent.
- A run with no new entries makes no model call.
- The first run records the current entries and sends nothing.

## When a service sends a webhook

```yaml
triggers:
  - name: issues
    webhook:
      secret: ${ISSUES_HOOK_SECRET}
    prompt: An event is below. If it is a new issue, label it and say who should look.
```

```sh
echo "$SECRET" | wardrik vault put ISSUES_HOOK_SECRET --org acme --for signing_secret
```

The service posts to `{base_url}/v1/hooks/{agent}/{trigger}`:

```text
https://agents.acme.example/v1/hooks/agt_01JF8X5RQ2M3V9ZK0B7Y4T6WHN/issues
```

- The request authenticates with the secret, either in the header `Authorization: Bearer SECRET` or
  as the last path segment, `.../issues/SECRET`.
- `verify: standard` checks a [Standard Webhooks](https://www.standardwebhooks.com/) signature
  instead.
- `verify: hmac` checks a signature that the service sends in a header of its own. See
  [Check an HMAC signature](#check-an-hmac-signature).
- The secret belongs to the agent's owner, and is stored with `--for signing_secret`.
- A request that fails verification returns `404`. The daemon must be reachable at `base_url`. See
  [Public HTTPS access](/run/public-address/).
- Each request costs a model call. Subscribe only to the events you need, and filter the rest
  with `when`.
- A request that the trigger already delivered doesn't send the agent another message. Wardrik
  recognizes a repeated request by its `Idempotency-Key` header, or else by its `webhook-id`
  header, or else by its body. It remembers the last 500 requests of each trigger.

### Check an HMAC signature

Many services sign each request with the HMAC-SHA256 of its body, keyed with a secret you share
with the service, and send the signature as hexadecimal in a header. Set `verify: hmac` and name
that header. If the service writes text before the signature, set it as `prefix`.

```yaml
triggers:
  - name: pushes
    webhook:
      secret: ${PUSH_HOOK_SECRET}
      verify: hmac
      header: X-Hub-Signature-256
      prefix: sha256=
    prompt: A push event is below. Say what changed.
```

- A request verifies only if the header holds `prefix` followed by the signature of the exact
  body Wardrik received.
- The header's name is matched without regard to case.
- Leave out `prefix` when the header holds only the signature.

### Filter requests

With `when`, the agent receives a request only when the `when` expression is true for it. The
expression reads the request's JSON body as `event`. See [Expressions](/reference/expressions/).

```yaml
triggers:
  - name: ci
    webhook:
      secret: ${CI_HOOK_SECRET}
      when: "event.action == 'completed' && event.workflow_run.conclusion == 'failure'"
    prompt: A CI run failed. Its event is below.
```

- A request for which `when` is false returns `202` and makes no model call. Its
  [`wardrik.trigger.fired`](/reference/events/) event has status `unmatched`.
- A body that isn't JSON is read as `null`, so an expression such as `event.action == 'completed'`
  is false for it.

## Start each run with no history

By default, each run of a trigger sends its message to the agent's main conversation. The run sees
every earlier run and every message that people sent there. Set `history: clear` to start each run
in a new conversation of its own, with no earlier messages:

```yaml
triggers:
  - name: sweep
    every: 30m
    prompt: Check the incident queue, and say what is new.
    history: clear
```

- Each run's conversation ID starts with the trigger's name, such as `sweep-k3j9q2xa`. Its title
  is the start of the trigger's prompt. List an agent's conversations with
  `wardrik agent conversations triage` or
  [`GET /v1/conversations`](/reference/http-api/#list-conversations).
- The agent keeps its instructions, its [files](/concepts/files-and-memory/) and shared knowledge
  in every run. To carry a finding from one run to the next, the agent writes it to a file.
- The agent writes a [digest](/reference/agent-files/#digest) of each run's conversation before it
  sleeps, unless the agent sets `digest: false`.
- You can't set `history: clear` together with `ask_in`, because `ask_in` names one conversation
  for every run. If a trigger has both, it is refused with a message that says to remove one.
- When an agent sets a trigger with `history: clear` from a chat thread, the trigger has no
  `ask_in`, and its runs don't answer in that thread.

## Change triggers

```sh
wardrik trigger set triage digest --every "0 17 * * 1-5" --prompt "Write up what happened today."
wardrik trigger rm triage digest
```

Over HTTP:

```sh
curl -X PUT -H "authorization: Bearer $TOKEN" -H "content-type: application/json" \
  http://127.0.0.1:4747/v1/agents/$AGENT/triggers/digest \
  -d '{"every": "0 17 * * 1-5", "prompt": "Write up what happened today."}'
```

- `wardrik reload` sets a file-defined agent's triggers to those in the file, and removes the rest.
- With `self/*` in its tools, an agent can set its own triggers. With `agents/*`, it can set
  another agent's. `self_schedule` and `agent_schedule` set a schedule; `*_trigger_set` sets any
  trigger. Each change needs approval unless the policy allows the tool by name.
- When an agent sets a trigger from a conversation, such as a chat thread, the trigger's `ask_in`
  is that conversation, and each run answers there. A trigger without `ask_in` sends its message
  to the agent's main conversation.
- `prompt_file: CHECKLIST.md` reads the prompt from the agent's
  [files](/concepts/files-and-memory/), so the agent can edit its own prompt.
- `notify: {to: [ops], on: [finished]}` sends each run's reply to a target. See
  [Send notifications](/build/notices/).

## Pause a trigger

```sh
wardrik trigger pause triage digest
wardrik trigger resume triage digest
```

- A paused trigger doesn't run. A paused webhook trigger returns `503`, so the service sends the
  request again later.
- `max_failures: 3` pauses a trigger after three failed runs in a row, such as a feed that can't
  be read. Any run that doesn't fail sets the count back to zero.
- A resumed trigger next runs at its first scheduled time after it resumes. Runs missed while it
  was paused don't run.
- A paused trigger stays paused through `wardrik reload` and when the agent is defined again.
- `wardrik trigger ls` shows `paused`, or `paused after failures`, in place of the next run.
- The audit and the agent's events record `wardrik.trigger.paused` and `wardrik.trigger.resumed`.
  To get notified when a trigger pauses itself, [listen](/build/listen/) for
  `wardrik.trigger.paused` with `reason: "failures"`.

## Details

- Feed entries and webhook bodies are [untrusted content](/concepts/outside-content/).
- A webhook with a repeated ID returns `202` and sends one message.
- If the agent can't accept the webhook, the daemon returns `503`, so the service retries.
- The agent receives the first 32,768 characters of a body.
- Triggers and their next run times survive a restart.

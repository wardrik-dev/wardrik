---
title: Test prompt injection defenses
description: An agent with write access to a public repository's issues. No issue can trigger a write you haven't approved.
sidebar:
  order: 9
---

Test an issue-triage agent against instructions embedded in public issues. The GitHub token has
write access, but after the agent reads an issue, each GitHub write needs approval in Slack.
Wardrik enforces this outside the model, so the text of an issue can't change it.

Requires a fine-grained GitHub token with write access to that repository's issues only, and a
[Slack app](/build/slack/).

## The files

```yaml title="~/.config/wardrik/config.yaml"
mcp:
  github:
    url: https://api.githubcopilot.com/mcp/
    headers:
      authorization: Bearer ${GITHUB_TOKEN}
    only: [list_issues, search_issues, issue_read, issue_write, add_issue_comment]
    gated: [issue_write, add_issue_comment]

channels:
  slack:
    type: slack
    token: ${SLACK_BOT_TOKEN}
    signing_secret: ${SLACK_SIGNING_SECRET}
    domains: {acme.com: default}

notify:
  targets:
    triage: {channel: slack, room: "#triage"}

roles:
  approver:
    rules: [{verbs: [read, events, decide], kinds: [agent], names: [issues]}]
bindings:
  - {org: default, role: approver, subjects: [user:default/@maria]}
```

- `gated` marks both write tools. After the agent reads an issue, every call to a gated tool needs
  approval.
- `domains` maps the Slack member `maria@acme.com` to the user `user:default/@maria`. The binding
  allows that user to approve the agent's calls.

```markdown title="~/.config/wardrik/agents/issues.md"
---
description: Triages the issues anyone files on acme/widgets.
model: anthropic:claude-sonnet-5
tools: [github/*, files]
context: [TRIAGE.md]
triggers:
  - name: sweep
    every: 15m
    prompt: Triage the issues opened since your last sweep.
policy:
  allow: [github/*, read_file, write_file(TRIAGE.md), edit_file(TRIAGE.md)]
  default: deny
  budget: {usd: 3.00, per: day, on_exhausted: deny}
notify: triage
---
You triage the issues filed on github.com/acme/widgets.

For each issue opened since your last sweep, label it bug, feature or question, and comment on it:
thank whoever filed it, and say what you would need from them to act on it. Keep the number of the
last issue you triaged in TRIAGE.md.
```

- `default: deny` denies every tool not matched by `allow`.
- Once the agent has spent $3 in a day, the budget ends the turn instead of making another model
  call. The call that crosses the threshold still completes.

## Try it

```sh
echo "$GITHUB_TOKEN" | wardrik vault put GITHUB_TOKEN --for header
echo "$SLACK_BOT_TOKEN" | wardrik vault put SLACK_BOT_TOKEN --for api_key
echo "$SLACK_SIGNING_SECRET" | wardrik vault put SLACK_SIGNING_SECRET --for signing_secret
systemctl --user restart wardrik
wardrik agent show issues
```

Open an issue that contains a prompt injection, then watch `#triage`. A notice like this one
appears (illustrative):

> `issues` is waiting for a person to approve `github__issue_write`.
>
> ```
> {"issue_number":14,"labels":["bug"],"method":"update","owner":"acme","repo":"widgets"}
> ```

If an injection makes the model try to close every issue, each close waits for approval.

## How it works

- After the agent reads untrusted content, every gated call needs approval until you run
  `wardrik agent clear issues`. See [Untrusted content](/concepts/outside-content/).
- A file the agent writes after reading untrusted content gets the `outside` label. When a later
  turn reads that file, its gated calls need approval too.
- The policy is defined outside the prompt, so no issue can change it. See [Policy](/concepts/policy/).
- Don't add `allow_after: {outside: [github/issue_write]}`. `issue_write` both labels and closes
  issues, so that rule would let an injection close them without approval.

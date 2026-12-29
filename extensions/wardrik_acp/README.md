# WardrikACP

**Let your [Wardrik](https://hexdocs.pm/wardrik) agents hand programming work to a coding agent,
such as Claude Code.**

Your agent describes the task. The coding agent edits the code in a git worktree of its own, and
your agent gets back the branch and its commits. When the coding agent asks for permission, such as
to run a command, your agent's policy decides.

Coding agents run over the [Agent Client Protocol](https://agentclientprotocol.com) (ACP). To try
one from an empty folder, follow [Get started](guides/getting-started.md).

## Install

```elixir
def deps do
  [
    {:wardrik, "~> 0.1.0"},
    {:wardrik_acp, "~> 0.1.0"}
  ]
end
```

Add the package to an app that runs a [Wardrik runtime](https://hexdocs.pm/wardrik/running-wardrik.html).
If you don't have a runtime yet, follow [Your first agent](https://hexdocs.pm/wardrik/getting-started.html), and then
[Add agents to your app](https://hexdocs.pm/wardrik/add-to-your-app.html), which defines `MyApp.AgentRuntime`.

## Start it

Start `WardrikACP` before your runtime, and offer the coding agent by name:

```elixir
children = [
  {WardrikACP,
   name: MyApp.ACP,
   worktrees: "/var/lib/my_app/worktrees",
   checkouts: [billing: [path: "/srv/billing", base: "origin/main", fetch: true]],
   harnesses: [
     claude: [
       command: "claude-agent-acp",
       env: %{"ANTHROPIC_API_KEY" => System.fetch_env!("ANTHROPIC_API_KEY")},
       meta: %{"claudeCode" => %{"options" => %{"settingSources" => []}}},
       context: ["CLAUDE.md", "AGENTS.md"]
     ]
   ]},
  {MyApp.AgentRuntime,
   capabilities: [coding: {WardrikACP, name: MyApp.ACP, harnesses: [:claude]}]}
]
```

- Each harness is a coding agent that speaks ACP over stdio. Every option is in
  `WardrikACP.Harness`.
- A checkout is a git repository with at least one commit. Its options are in
  `WardrikACP.Checkout`.
- A coding agent starts when a call first needs it. It stops after `idle` milliseconds with no
  call attached.
- `settingSources: []` stops Claude Code from loading `~/.claude` and the repository's
  `.claude/settings.json`, so neither one can allow a tool.

## Give an agent the tool

```elixir
scope = MyApp.AgentRuntime.as("maria")

Wardrik.Agent.define(scope, "builder",
  model: "anthropic:claude-haiku-4-5",
  tools: ["coding"],
  policy: [
    allow: ["claude"],
    deny: ["claude/delete"],
    default: [read_only: :allow, else: :ask]
  ]
)
```

`allow: ["claude"]` lets the agent send Claude Code a task without asking a person. Claude Code's edits and
commands still ask.

The model calls `claude` with these arguments:

| Argument | Value |
|---|---|
| `task` | What to do. |
| `checkout` | The name of a checkout. Optional, and only offered when there are checkouts. |
| `work` | A name for the piece of work, such as `fix-login`. |

- Each `work` name has its own worktree, branch and session. A later call with the same name
  continues them.
- The branch is `wardrik/<agent>/<conversation>/<work>`, cut from the checkout's `base`.
- Pass `checkouts: [:billing]` to limit the checkouts an agent may use.
- Without `checkout`, the work has a scratch directory of its own in `worktrees`, with no
  repository or branch. The same `work` name continues it.

The call returns a map:

```elixir
%{
  "message" => "Fixed the login redirect and added a test.",
  "stop_reason" => "end_turn",
  "branch" => "wardrik/builder/_/fix-login",
  "worktree" => "/var/lib/my_app/worktrees/claude/billing/builder/_/fix-login",
  "head" => "9c1e2f0...",
  "commits" => [%{"sha" => "9c1e2f0...", "subject" => "Fix the login redirect"}],
  "refused" => []
}
```

- `message` is the text the coding agent sent after its last tool call.
- `refused` lists each request the middleware refused, with its reason.
- Work without a checkout returns `"directory"` in place of `"branch"`, `"worktree"`, `"head"`
  and `"commits"`.

## Permission requests

Each permission request from the coding agent runs through the agent's middleware as a tool call.

| ACP request | Tool call |
|---|---|
| tool kind | name, such as `claude__execute` (`claude/execute` in a policy) |
| `rawInput` | arguments, such as `%{"command" => "mix test"}` |
| `locations` | resources, so `"claude/edit(lib/*)"` matches by path |

- Kinds `read`, `search`, `think` and `fetch` are `read_only`. `delete` is `destructive`. Every
  other kind is `gated`.
- An approval answers `allow_once`. A refusal answers `reject_once`. `allow_always` is never
  chosen.
- After a `fetch`, the call's later requests and its answer carry the `"outside"` label.
- Each request's ID is `<call ID>:<ACP toolCallId>`, so events show it as a call of its own.
- A parked request parks the call. Answer the call, and the answer goes to the request:

```elixir
Wardrik.Agent.approve(scope, agent: "builder", interrupt: "call_123")
```

## Run without asking

A coding agent can work with no person in the loop, in one of two ways.

**The policy decides each request.** Claude Code still asks, and no request parks:

```elixir
Wardrik.Agent.define(scope, "builder",
  model: "anthropic:claude-haiku-4-5",
  tools: ["coding"],
  policy: [
    allow: ["claude/*"],
    deny: ["claude/delete", "claude/execute(command = git push*)"]
  ]
)
```

- Deny rules still refuse, and each decision is a `[:wardrik_policy, :decision]` event.
- After a `fetch`, gated requests ask again. List in `allow_after: %{"outside" => [...]}` the ones
  that may still run.
- The work stays on its branch until you merge it.

**The coding agent decides each request.** Set its own mode:

```elixir
claude_open: [
  command: "claude-agent-acp",
  meta: %{"claudeCode" => %{"options" => %{"settingSources" => []}}},
  options: %{"mode" => "bypassPermissions"}
]
```

- Claude Code sends no requests, so no middleware sees its commands. The worktree, the branch,
  `timeout` and cost are its only limits.
- `"acceptEdits"` allows edits and still asks before commands.
- Claude Code refuses `bypassPermissions` as root outside a sandbox.

## Parked, stopped and restarted

| Event | What the next call does |
|---|---|
| A request parked. The coding agent is still running. | Answers the request it holds. |
| A request parked. The coding agent stopped. | Loads or resumes the session, or starts one. Sends the person's decision, and allows that request once. |
| Wardrik restarted while the call ran. | The call parks as `:in_doubt`. On approval, the coding agent is told to check the working directory and finish. |
| The call was stopped or timed out. | The prompt was cancelled. The next call sends a new prompt. |

## Clean up worktrees

```elixir
WardrikACP.sweep(MyApp.ACP)
#=> ["/var/lib/my_app/worktrees/claude/billing/builder/_/fix-login"]
```

- A sweep removes each worktree whose work is in its checkout's `base`, with its branch. Merged,
  squashed and cherry-picked work all count.
- A worktree stays while a call uses its coding agent, while a request waits, and while it has
  changes or untracked files. An idle coding agent is stopped first.
- A sweep removes each scratch directory not used for `scratch` milliseconds: a week unless set.
  It stays while a call uses its coding agent and while a request waits.
- A sweep runs at start, then every `sweep` milliseconds: a day unless set. `sweep: :infinity`
  turns it off.

## Costs

A `usage_update` with a cost in `USD` adds what each call spent to the call's `usd` measurement.
Budgets count it.

## Telemetry

- `[:wardrik_acp, :update]` for each ACP session update. Metadata: `:agent_id`, `:span`,
  `:harness`, `:update`.
- `[:wardrik_acp, :sweep]` after each sweep. Measurements: `:removed`. Metadata: `:acp`,
  `:removed`.

## Guides

| To | Read |
| --- | --- |
| Run Claude Code for the first time | [Get started](guides/getting-started.md) |
| Choose the options of a coding agent | `WardrikACP.Harness` |
| Choose the repositories | `WardrikACP.Checkout` |
| Decide what it may do alone | [Policies](https://hexdocs.pm/wardrik/policies.html), [Approvals](https://hexdocs.pm/wardrik/approvals.html) |

## Related

- [Get started](guides/getting-started.md) runs Claude Code end to end in IEx.
- [Apply policies](https://hexdocs.pm/wardrik/policies.html) covers rules, judges and budgets.
- [WardrikComputer](https://hexdocs.pm/wardrik_computer) gives agents Linux computers of their own.
- [Connect coding agents](https://docs.wardrik.tech/build/harnesses/) explains how to set up coding agents in the
  daemon.
- [Wardrik](https://hexdocs.pm/wardrik) runs agents in your Elixir app.

## License

Apache-2.0

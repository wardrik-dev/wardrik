# Get started

Run Claude Code as a tool of a [Wardrik](https://hexdocs.pm/wardrik) agent, from a fresh IEx session.
The agent sends Claude Code a task. Claude Code asks before each change. You approve each change, see
the commit, and sweep the worktree once the work is merged.

Requires Node.js, git, an Anthropic API key, and Claude Code signed in or the same key.

## 1. Install the ACP adapter

```sh
npm install -g @agentclientprotocol/claude-agent-acp
claude-agent-acp --version
```

`claude-agent-acp` runs Claude Code over ACP. It uses Claude Code's sign-in from `~/.claude`, or
`ANTHROPIC_API_KEY` from the harness's `env`.

## 2. Make a repository

```sh
mkdir -p ~/acp-demo && cd ~/acp-demo
git init -b main
printf 'defmodule Demo do\n  def hello, do: "Hello"\nend\n' > demo.ex
printf '# Demo\n\nOne module, demo.ex. Keep changes small.\n' > AGENTS.md
git add . && git commit -m "First"
```

## 3. Start the runtime

Start `iex`, then paste this with your key:

```elixir
Mix.install([
  {:wardrik, "~> 0.1.0"},
  {:wardrik_acp, "~> 0.1.0"}
])

System.put_env("ANTHROPIC_API_KEY", "sk-ant-...")

defmodule MyApp.AllowAll do
  @behaviour Wardrik.Authorizer
  @impl true
  def authorize(_request, _opts), do: :ok
end

defmodule MyApp.Agents do
  @behaviour Wardrik.Resolver
  @impl true
  def resolve(_request, _opts) do
    {:ok, %Wardrik.Resolved{principal: Wardrik.principal("maria")}}
  end
end

defmodule MyApp.AgentRuntime do
  use Wardrik, otp_app: :my_app
end

children = [
  {WardrikACP,
   name: MyApp.ACP,
   worktrees: Path.expand("~/acp-demo-worktrees"),
   checkouts: [demo: Path.expand("~/acp-demo")],
   harnesses: [
     claude: [
       command: "claude-agent-acp",
       env: %{"ANTHROPIC_API_KEY" => System.fetch_env!("ANTHROPIC_API_KEY")},
       meta: %{"claudeCode" => %{"options" => %{"settingSources" => []}}},
       options: %{"mode" => "default"},
       context: ["AGENTS.md"]
     ]
   ]},
  {MyApp.AgentRuntime,
   authorizer: {MyApp.AllowAll, []},
   resolver: {MyApp.Agents, []},
   capabilities: [coding: {WardrikACP, name: MyApp.ACP, harnesses: [:claude]}]}
]

{:ok, _} = Supervisor.start_link(children, strategy: :rest_for_one)
```

- The example authorizer permits every operation. Implement access checks for your app.
- `settingSources: []` stops Claude Code from loading `~/.claude/settings.json` and the
  repository's `.claude/`, so neither one can allow a tool.
- `mode: default` makes Claude Code ask before each change. Its own default, `auto`, may not ask.
- `AGENTS.md` is added to Claude Code's instructions.

## 4. Watch what Claude Code does

```elixir
:telemetry.attach("claude", [:wardrik_acp, :update], fn _name, _measured, %{update: update}, _config ->
  case update do
    %{"sessionUpdate" => "tool_call", "title" => title} -> IO.puts("claude: #{title}")
    _other -> :ok
  end
end, nil)
```

## 5. Define an agent

```elixir
scope = MyApp.AgentRuntime.as("maria")

{:ok, builder} =
  Wardrik.Agent.define(scope, "builder",
    model: "anthropic:claude-haiku-4-5",
    instructions: "You send coding work to the claude tool, then say what it did.",
    tools: ["coding"],
    policy: [
      allow: ["claude"],
      deny: ["claude/delete"],
      default: [read_only: :allow, else: :ask]
    ]
  )
```

- `allow: ["claude"]` lets the agent send Claude Code a task without asking you. The rule doesn't cover
  what Claude Code then asks to do.
- Claude Code's reads and searches run. Its edits and commands ask a person.
- The policy refuses a delete, and Claude Code receives the refusal.

## 6. Ask for a change

```elixir
{:waiting, [request]} =
  Wardrik.Agent.reply(scope, builder, """
  Use claude on the demo checkout, work add-greet: add greet/1 to demo.ex, returning
  "Hello, NAME!", then commit it.
  """)

request.message
#=> "claude/edit needs your approval."
request.arguments
#=> %{"file_path" => ".../demo.ex", "old_string" => "...", "new_string" => "...", ...}
```

`{:waiting, [request]}` means that a request from Claude Code needs your answer.

## 7. Answer each request

Claude Code asks again for each edit and each command. This helper waits until the agent asks for
something or finishes, and returns the requests that wait for you:

```elixir
defmodule Wait do
  def next(scope) do
    Process.sleep(1_000)
    {:ok, builder} = Wardrik.Agent.read(scope, "builder")
    if builder.status == :running, do: next(scope), else: Wardrik.Interrupts.list(scope)
  end
end
```

Approve the edit, then wait for the next request:

```elixir
{:ok, _decisions} = Wardrik.Agent.approve(scope, interrupt: request)

{:ok, [request]} = Wait.next(scope)
request.arguments
#=> %{"command" => "git add demo.ex && git commit -m ...", ...}
```

- Approve each request the same way until `Wait.next(scope)` returns `{:ok, []}`.
- To refuse a request, run `Wardrik.Agent.deny(scope, interrupt: request, reason: "Not that file.")`.
  Claude Code receives the reason and carries on without the change.

## 8. See the result

```sh
cd ~/acp-demo
git log --oneline main..wardrik/builder/_/add-greet
git diff main wardrik/builder/_/add-greet
```

The worktree is in `~/acp-demo-worktrees/claude/demo/builder/_/add-greet`. `main` is unchanged.

## 9. Continue the same work

```elixir
{:waiting, [request]} =
  Wardrik.Agent.reply(
    scope,
    builder,
    "Use claude on the same work, add-greet: add a doc to greet/1, then commit."
  )
```

The same `work` name resumes the session and branch. Answer each request as in step 7.

## 10. Merge, then sweep

```sh
cd ~/acp-demo
git merge --squash wardrik/builder/_/add-greet && git commit -m "Add greet/1"
```

```elixir
WardrikACP.sweep(MyApp.ACP)
#=> [".../acp-demo-worktrees/claude/demo/builder/_/add-greet"]
```

The sweep removes the worktree and its branch, because `main` has the work. A sweep also runs every
day.

## Next

- [Run Wardrik](https://hexdocs.pm/wardrik/running-wardrik.html) for configuration in your app, and storage
  that lasts.
- `WardrikACP.Harness` for every harness option, and `WardrikACP.Checkout` for `base` and `fetch`.
- `Wardrik.Policy` for rules that match a request's arguments,
  such as `"claude/execute(command = mix test)"`.

# WardrikLua

**Let your [Wardrik](https://hexdocs.pm/wardrik) agents write small programs and run them in a
sandbox.**

An agent gets the tool `run_lua`. The code that it writes can call the agent's other tools, so one
run can do work that would take the model many calls: read fifty files, filter what they hold, and
write a summary. The code can't reach your app, its files or the network.

## Install

```elixir
def deps do
  [
    {:wardrik, "~> 0.1.0"},
    {:wardrik_lua, "~> 0.1.0"}
  ]
end
```

## Give an agent Lua

Add the package to an app that runs a [Wardrik runtime](https://hexdocs.pm/wardrik/running-wardrik.html).
If you don't have a runtime yet, follow [Your first agent](https://hexdocs.pm/wardrik/getting-started.html), and then
[Add agents to your app](https://hexdocs.pm/wardrik/add-to-your-app.html), which defines `MyApp.AgentRuntime`.

Set `ANTHROPIC_API_KEY`, and offer `run_lua` by name:

```elixir
children = [
  {MyApp.AgentRuntime,
   capabilities: [run_lua: {WardrikLua, limits: [timeout_ms: :timer.seconds(5)]}]}
]
```

List `run_lua` in the agent's definition, and ask the agent something:

```elixir
scope = MyApp.AgentRuntime.as("maria")

{:ok, agent} =
  Wardrik.Agent.define(scope, "agt_triage",
    model: "anthropic:claude-haiku-4-5",
    tools: ["run_lua"]
  )

Wardrik.Agent.reply(scope, agent, "What's the sum of the first 100 prime numbers?")
```

## Tools as functions

The agent's other tools are in the table `tools`, each taking one table of named arguments:

```lua
local lines = {}
for _, file in ipairs(tools.list_files{pattern = "inbox/*.md"}.files) do
  lines[file.path] = tools.read_file{path = file.path}.lines
end
return lines
```

- Each call goes through the agent's middleware, so the agent's policy decides each one.
- A call returns what the tool answers, decoded from JSON, or raises its error. `pcall` catches
  it.
- A call that needs a person's approval fails inside Lua. The model makes that call on its own.
- Labels such as `"outside"` carry over. Later calls in the run carry the labels, and `run_lua`'s answer
  does too.
- Pass `tools: :read_only` to reach only read-only tools. `run_lua` is then read only itself.

## Skills

Give `run_lua` a library, and an agent keeps scripts as files and runs them by path:

```elixir
capabilities: [run_lua: {WardrikLua, library: {MyApp.LuaLibrary, []}}]
```

```json
{"path": "skills/triage.lua", "args": {"since": "2026-12-01"}}
```

- The script reads its inputs from the table `args`.
- `require "lib.csv"` loads `lib/csv.lua` from the same library, once in each run.
- A library returns each script's labels, and the run carries them. Policy then decides a
  script's tool calls as if the agent had read what the script's writer had read.
- A library reads the agent's files, shared trees included, with
  `Wardrik.Workspace.read/2`. See `WardrikLua.Library`.

## The sandbox

- The VM is [lua](https://hexdocs.pm/lua), written in Elixir. It reaches nothing but the agent's
  tools: not the node's files, network or environment.
- `string`, `table`, `math`, `utf8`, `os.time`, `os.date`, `json.encode` and `json.decode` work.
  `io`, `load` and `os.execute` raise an error. `require` raises one if there's no library.
- Each run has a deadline, a memory cap, a step cap, a call depth and a cap on tool calls. See
  `WardrikLua.Sandbox.Limits`.

## Guides

| To | Read |
| --- | --- |
| See how code calls the agent's tools | `WardrikLua.Tools` |
| Limit time and memory | `WardrikLua.Sandbox.Limits` |
| Keep scripts for later | `WardrikLua.Library`, `WardrikLua.Modules`, [Agent files](https://hexdocs.pm/wardrik/files.html) |
| Decide which calls the code may make | [Policies](https://hexdocs.pm/wardrik/policies.html) |

## Related

- [WardrikComputer](https://hexdocs.pm/wardrik_computer) gives agents a Linux computer when a script isn't enough.
- [Skills](https://docs.wardrik.tech/build/skills/) explains how agents use skills in the daemon.
- [Wardrik](https://hexdocs.pm/wardrik) runs agents in your Elixir app.

## License

Apache-2.0

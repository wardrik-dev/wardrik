# WardrikLua

Lua 5.3 for agents. The `run_lua` tool runs code an agent writes in a sandbox and returns the
value. The code calls the agent's other tools as Lua functions, so one run can do work that would
take the model many calls: read fifty files, filter what they hold, and write a summary.

```elixir
def deps do
  [
    {:wardrik_lua, "~> 0.1.0-rc.6"}
  ]
end
```

## Usage

Run the example in a fresh IEx session. Set `ANTHROPIC_API_KEY` before starting IEx.

```elixir
Mix.install([{:wardrik_lua, "~> 0.1.0-rc.6"}])

children = [
  {WardrikCore.Backends.MemoryStore, name: :agents},
  {WardrikCore, backend: {WardrikCore.Backends.MemoryStore, name: :agents}}
]

{:ok, _supervisor} = Supervisor.start_link(children, strategy: :rest_for_one)

{:ok, agent} =
  WardrikCore.start_agent(
    agent_id: "agt_triage",
    model: "anthropic:claude-haiku-4-5",
    capabilities: [{WardrikLua, limits: [timeout_ms: :timer.seconds(5)]}]
  )
```

With [Wardrik](https://hexdocs.pm/wardrik), offer it by name, then list `run_lua` in a definition's
`tools`:

```elixir
config :my_app, MyApp.AgentRuntime, capabilities: [run_lua: WardrikLua]
```

Enable `run_lua` in the agent's definition. Use the scope returned by your runtime's `as/2`:

```elixir
scope = MyApp.AgentRuntime.as("maria")

Wardrik.Agent.define(scope, "agt_triage",
  model: "anthropic:claude-haiku-4-5",
  tools: ["run_lua"]
)
```

See [Run Wardrik](https://hexdocs.pm/wardrik/running-wardrik.html) for runtime setup.

## Tools as functions

The agent's other tools are in the table `tools`, each taking one table of named arguments:

```lua
local lines = {}
for _, file in ipairs(tools.list_files{pattern = "inbox/*.md"}.files) do
  lines[file.path] = tools.read_file{path = file.path}.lines
end
return lines
```

- Each call goes through the agent's middleware, so its policy decides each one as it decides
  the model's calls.
- A call returns what the tool answers, decoded from JSON, or raises its error. `pcall` catches
  it.
- A call that needs a person's approval fails inside Lua. The model makes that call on its own.
- Labels such as `"outside"` carry over: later calls see them, and so does `run_lua`'s answer.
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
- `require "lib.csv"` loads `lib/csv.lua` from the same library, once a run.
- A library returns each script's labels, and the run carries them. Policy then decides a
  script's tool calls as if the agent had read what the script's writer had read.
- With Wardrik, a library reads the agent's files, shared trees included, with
  `Wardrik.Workspace.read/2`. See `WardrikLua.Library`.

## The sandbox

- The VM is [lua](https://hexdocs.pm/lua), written in Elixir. It reaches nothing but the agent's
  tools: not the node's files, network or environment.
- `string`, `table`, `math`, `utf8`, `os.time`, `os.date`, `json.encode` and `json.decode` work.
  `io`, `load`, `os.execute` and the like raise, and so does `require` without a library.
- Each run has a deadline, a memory cap, a step cap, a call depth and a cap on tool calls. See
  `WardrikLua.Sandbox.Limits`.

## License

Apache-2.0

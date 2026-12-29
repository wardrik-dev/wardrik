# Define agents

> See it in action: [Configure agent tools](../notebooks/tools-demo.livemd)

A definition says what an agent is: model, instructions, tools and policy. Wardrik keeps it, and
starts the agent from it each time it wakes.

## Setup

Wardrik's options say what the names in a definition mean.

```elixir
Mix.install([{:wardrik, "~> 0.1.0"}])

defmodule MyApp.Orders do
  @behaviour Wardrik.Capability

  @impl true
  def tools(_context, orders) do
    [
      Wardrik.Tool.new!(
        name: "order_status",
        description: "Says where an order is.",
        schema: [order_id: [type: :string, required: true]],
        run: fn %{order_id: id}, _context -> {:ok, Map.get(orders, id, "unknown")} end
      )
    ]
  end
end

{:ok, _} =
  Wardrik.start_link(
    name: MyApp.AgentRuntime,
    authorizer: {Wardrik.Authorizer.AllowAll, []},
    resolver: {Wardrik.Resolver.Nobody, []},
    capabilities: [orders: {MyApp.Orders, %{"A-1" => "shipped"}}],
    policies: [careful: [ask: ["order_*"], deny: ["shell/*"]]]
  )

scope = Wardrik.as(MyApp.AgentRuntime, "maria")
```

- `:capabilities` - tools by name, each a `Wardrik.Capability`.
- `:policies` - policies by name.
- `:mcp` - MCP servers. See [MCP servers](servers.md).
- `:idle_timeout` - seconds an agent idles before it sleeps. `900` unless set.

## Define one

```elixir
scope = Wardrik.as(MyApp.AgentRuntime, "maria")

Wardrik.Agent.define(scope, "agt_assistant",
  model: "anthropic:claude-haiku-4-5",
  instructions: "You answer questions about Maria's orders.",
  tools: ["orders", "files"],
  policy: [ask: ["order_status"], budget: [tokens: 400_000, per: :day]],
  timeout: 600
)
#=> {:ok, %Wardrik.Agent{id: "agt_assistant", status: :idle, ...}}

# Define it again to change it. A running agent takes it from its next turn.
Wardrik.Agent.define(scope, "agt_assistant",
  model: "anthropic:claude-haiku-4-5",
  tools: ["orders"],
  policy: "careful"
)

Wardrik.Agent.definition(scope, "agt_assistant")
#=> {:ok, %Wardrik.Definition{model: "anthropic:claude-haiku-4-5", policy: "careful", ...}, []}
```

- Your app picks the ID: 1 to 255 characters, no control characters. Wardrik never parses it.
- A definition can also be a `Wardrik.Definition.new!/1`, JSON, or an agent file's YAML.
- `definition/2`'s last element lists tools it names that offer nothing yet.
- A name Wardrik doesn't offer returns `invalid_request`. An unsupported key returns `not_supported`.

## Definition fields

See `Wardrik.Definition` and the protocol's `agent_definition` schema for all fields and defaults.
Configure tools by name:

`tools` takes:

- a capability by name, such as `"orders"`, or `"files"` for a file tree of its own.
- `"github/*"` for every tool of an MCP server.
- `"workers/*"` for tools workers offer. See `Wardrik.Workers`.
- `"agents/*"` and `"self/*"` to work with agents. See `Wardrik.AgentTools`.
- `"ops/read"` to read runs, events, the audit, approvals, nodes and resource use, or
  `"ops/agent.runs"`, `"ops/agent.stop"` and the like for one operation. See
  `Wardrik.OperationTools`.
- `"*"` for everything but `agents/*`, `self/*` and `ops/`.

## Sleep and wake

An agent sleeps after `idle_timeout`. Asking, deciding or signing in wakes it. Reading doesn't.

```elixir
scope = Wardrik.as(MyApp.AgentRuntime, "maria")

Wardrik.Agent.stop(scope, "agt_assistant")
Wardrik.Agent.read(scope, "agt_assistant")
#=> {:ok, %Wardrik.Agent{id: "agt_assistant", status: :asleep, ...}}
```

| Function | Does |
| --- | --- |
| `Wardrik.Agent.stop/3` | Puts it to sleep. |
| `Wardrik.Agent.spawn/2` | Wakes it. |
| `Wardrik.Agent.clear/3` | Empties its conversation. `conflict` while it runs. |
| `Wardrik.Agent.forget/2` | Deletes it, its conversations and its definition. |
| `Wardrik.Agent.calls/3` | Lists the tool calls it's running. |
| `Wardrik.Agent.kill/2` | Stops one call. The model gets an error. |
| `Wardrik.Agents.cancel/2` | Stops what many agents are doing. |
| `Wardrik.Agents.forget/2` | Forgets many agents. |

Each change goes in the [audit](events.md#the-audit).

## Conversations

An agent can have multiple conversations. Each conversation has its own history:

```elixir
scope = Wardrik.as(MyApp.AgentRuntime, "maria")

Wardrik.Agent.ask(scope, "agt_assistant", "Where's order A-1?", conversation: "C1")
Wardrik.Agent.reply(scope, "agt_assistant", "And order A-2?", conversation: "C1")
```

- Each has its own history, log and queue, and runs on the agent's definition.
- Your app picks its ID. Your authorizer sees it as its agent, `{:agent, "agt_assistant"}`.
- Over HTTP: `/v1/agents/{agent}/conversations/{conversation}`.

## Agents started in code

A definition is data, and the store keeps it. You can also start an agent from code, and
give it your tool modules directly:

```elixir
defmodule MyApp.Books do
  @behaviour Wardrik.Capability

  @impl true
  def tools(_context, _opts) do
    [
      Wardrik.Tool.new!(
        name: "pay_bill",
        description: "Pays a bill.",
        schema: [bill_id: [type: :string, required: true]],
        run: fn %{bill_id: id}, _context -> {:ok, "Paid #{id}."} end
      )
    ]
  end
end

Wardrik.start_agent(MyApp.AgentRuntime,
  agent_id: "agt_books",
  model: "anthropic:claude-haiku-4-5",
  capabilities: [MyApp.Books],
  policy: [ask: ["pay_bill"]]
)
#=> {:ok, #PID<0.938.0>}
```

- It takes what `WardrikCore.start_agent/2` takes, plus `:policy`.
- The agent is held to its own policy, the one your resolver gives it, and Wardrik's `:policy`.
- It runs until you stop it.

## Next

[Agent files](files.md) gives an agent files that it can read and write.

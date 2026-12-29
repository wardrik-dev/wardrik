# Give the agent a tool

A tool is a function in your app that the model can call. This guide gives the support agent a tool
that looks up an order.

## Write the tool

A module that returns tools is a `Wardrik.Capability`. Start a new IEx session with
`ANTHROPIC_API_KEY` set, and paste this:

```elixir
Mix.install([{:wardrik, "~> 0.1.0"}])

defmodule MyApp.OrderTools do
  @behaviour Wardrik.Capability

  @orders %{"1042" => "Walnut desk, delivered yesterday", "1043" => "Desk lamp, in transit"}

  @impl true
  def tools(_context, _opts) do
    [
      Wardrik.Tool.new!(
        name: "look_up_order",
        # The model reads the description to decide when to call the tool.
        description: "Looks up an order by its number.",
        # The arguments that the model must send.
        schema: [id: [type: :string, required: true]],
        # Your code. The model reads what it returns.
        run: fn %{id: id}, _context -> {:ok, Map.get(@orders, id, "There's no order #{id}.")} end
      )
    ]
  end
end

{:ok, _pid} =
  Wardrik.start_link(
    name: MyApp.AgentRuntime,
    authorizer: {Wardrik.Authorizer.AllowAll, []},
    resolver: {Wardrik.Resolver.Nobody, []},
    # New: tools that agents can use, by name.
    capabilities: [orders: MyApp.OrderTools]
  )

scope = Wardrik.as(MyApp.AgentRuntime, "maria")

{:ok, _agent} =
  Wardrik.Agent.define(scope, "support",
    model: "anthropic:claude-haiku-4-5",
    instructions: "You answer questions from a shop's customers. Be brief.",
    # New: this agent uses the tools named "orders" above.
    tools: ["orders"]
  )

{:ok, reply} = Wardrik.Agent.reply(scope, "support", "Where's my order 1042?")
IO.puts(reply.text)
```

The agent answers that the walnut desk was delivered yesterday. The model asked for `look_up_order`
with the ID `1042`, your function ran, and the model wrote its answer from the result.

A tool is offered in two steps. `:capabilities` says which tools exist, and an agent's `tools` says
which of them that agent can use. An agent that doesn't list `"orders"` can't look up an order.

## See what the agent did

Each tool call is recorded as an event:

```elixir
scope = Wardrik.as(MyApp.AgentRuntime, "maria")

{:ok, page} = Wardrik.Agent.events(scope, "support", types: ["wardrik.tool_call.completed"])

for event <- page.events, do: event.data["tool"]["name"]
#=> ["look_up_order"]
```

## Next

Looking up an order is safe. A refund isn't, so
[Ask before a refund](first-approval.md) adds one that waits for a person. Keep this IEx session open.

For everything a tool can declare, see `Wardrik.Tool`.

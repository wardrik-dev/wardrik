# Ask before a refund

Some tool calls need a person's approval first. This guide adds a refund tool to the support agent,
and a rule that makes each refund wait.

You can't rely on the agent's instructions for this, because a message can persuade a model to
ignore them. A policy is checked in code before each call runs, and the model can't change it.

## Add the rule

Start a new IEx session with `ANTHROPIC_API_KEY` set, and paste this:

```elixir
Mix.install([{:wardrik, "~> 0.1.0"}])

defmodule MyApp.OrderTools do
  @behaviour Wardrik.Capability

  @impl true
  def tools(_context, _opts) do
    [
      Wardrik.Tool.new!(
        name: "refund_order",
        description: "Refunds an order in full.",
        schema: [id: [type: :string, required: true]],
        run: fn %{id: id}, _context ->
          IO.puts("Refunding order #{id}")
          {:ok, "Refunded order #{id}."}
        end
      )
    ]
  end
end

{:ok, _pid} =
  Wardrik.start_link(
    name: MyApp.AgentRuntime,
    authorizer: {Wardrik.Authorizer.AllowAll, []},
    resolver: {Wardrik.Resolver.Nobody, []},
    capabilities: [orders: MyApp.OrderTools]
  )

scope = Wardrik.as(MyApp.AgentRuntime, "maria")

{:ok, _agent} =
  Wardrik.Agent.define(scope, "support",
    model: "anthropic:claude-haiku-4-5",
    instructions: "You help a shop's customers. When someone asks for a refund, refund the order.",
    tools: ["orders"],
    # New: a refund waits for a person, who reads this message.
    policy: [ask: %{"refund_order" => "Refunds need a person."}]
  )

{:waiting, [refund]} =
  Wardrik.Agent.reply(scope, "support", "Order 1042 arrived broken. Refund it, please.")

refund.message
#=> "Refunds need a person."
```

`reply/3` returned `{:waiting, calls}` instead of `{:ok, reply}`. Nothing was printed, because the
refund hasn't run.

## Approve it

`Wardrik.Interrupts.list/2` finds the calls that wait, so the person who approves doesn't have to be
the one who asked. Your app might show them on an admin page:

```elixir
admin = Wardrik.as(MyApp.AgentRuntime, "ana")

{:ok, [refund]} = Wardrik.Interrupts.list(admin)
{:ok, _decisions} = Wardrik.Agent.approve(admin, interrupt: refund)
# Refunding order 1042
```

The refund runs now, and the agent carries on with its answer. To refuse a call, use
`Wardrik.Agent.deny/2` with a `reason:`, which the model reads.

## Next

The agent works in IEx. [Add agents to your app](add-to-your-app.md) moves it into your supervision
tree and keeps it on disk.

To try rules on their own, open the [Tool policies](../notebooks/policies-demo.livemd) Livebook. For
every kind of rule, see [Policies](policies.md).

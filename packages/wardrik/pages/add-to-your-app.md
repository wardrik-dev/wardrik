# Add agents to your app

Run agents in your app's supervision tree, keep them on disk, and call them from your own code. This
guide uses `MyApp.OrderTools` from [Give the agent a tool](first-tool.md), saved in
`lib/my_app/order_tools.ex`.

## Install

Add Wardrik to `mix.exs`, and run `mix deps.get`:

```elixir
{:wardrik, "~> 0.1.0"}
```

## Start it with your app

Define a module for the runtime in `lib/my_app/agent_runtime.ex`:

```elixir
defmodule MyApp.AgentRuntime do
  use Wardrik, otp_app: :my_app
end
```

Add the module to the children in `lib/my_app/application.ex`, after your repo:

```elixir
children = [
  MyApp.Repo,
  MyApp.AgentRuntime,
  MyAppWeb.Endpoint
]
```

Set its options in `config/runtime.exs`. They're the options that you gave `Wardrik.start_link/1`, and
a store:

```elixir
config :my_app, MyApp.AgentRuntime,
  authorizer: {Wardrik.Authorizer.AllowAll, []},
  resolver: {Wardrik.Resolver.Nobody, []},
  capabilities: [orders: MyApp.OrderTools],
  # New: agents and their conversations are kept in this directory.
  store: {Wardrik.Store.EKV, data_dir: "/var/lib/my_app/agents"}
```

Agents now carry on after a restart. If your app already uses Postgres, you can keep agents there
instead. See [Run Wardrik](running-wardrik.md#stores).

## Call the agent from your code

Put the calls in a module of your own, so that the rest of your app doesn't need to know about
scopes:

```elixir
defmodule MyApp.Support do
  @moduledoc "The shop's support agent."

  def create_agent(user) do
    Wardrik.Agent.define(scope(user), "support",
      model: "anthropic:claude-haiku-4-5",
      instructions: "You answer questions from a shop's customers. Be brief.",
      tools: ["orders"]
    )
  end

  def ask(user, question), do: Wardrik.Agent.reply(scope(user), "support", question)

  # Wardrik takes a user's ID as text.
  defp scope(user), do: Wardrik.as(MyApp.AgentRuntime, to_string(user.id))
end
```

Create the agent once. It's kept in the store, so you don't create it again when the app starts:

```elixir
{:ok, _agent} = MyApp.Support.create_agent(current_user)
{:ok, reply} = MyApp.Support.ask(current_user, "Where's my order 1042?")
```

`reply/3` waits for the whole answer. To show words as the model writes them, such as in a LiveView,
see [Talk to agents](talking.md#send-to-a-process).

## Next

Every user can still do everything, and all of them share one agent.
[Connect agents to your users](users-and-agents.md) gives each user an agent that only they can use.

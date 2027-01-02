# Run several runtimes

One app can run more than one runtime. Each runtime has its own agents, policies, models, tools and
secrets, and sees nothing of the others.

Most apps need only one runtime. Use several when parts of your app need different settings for the whole
runtime, or data that stays apart. For example, the agents that answer customers and the agents that
run your operations can have different policies and different secrets.

- To keep one customer's agents from another customer, you don't need a runtime for each customer. See
  [Who may do what](access.md).
- To run more agents than one machine can hold, add [nodes](running-wardrik.md#nodes) to the same
  runtime.

## Give each runtime a scope

Make each runtime a module:

```elixir
defmodule MyApp.SupportAgents do
  use Wardrik, otp_app: :my_app
end

defmodule MyApp.OpsAgents do
  use Wardrik, otp_app: :my_app
end
```

Configure each one by its module in `config/runtime.exs`. `MyApp.Authorizer` is the authorizer that
your app defines:

```elixir
config :my_app, MyApp.SupportAgents,
  authorizer: {MyApp.Authorizer, []},
  resolver: {Wardrik.Resolver.Nobody, []},
  policy: [deny: ["shell/*"]]

config :my_app, MyApp.OpsAgents,
  authorizer: {MyApp.Authorizer, []},
  resolver: {Wardrik.Resolver.Nobody, []},
  policy: [ask: ["shell/*"]]
```

Then build one store in your application module, and give each runtime a scope of it. `MyApp.Repo` is
your app's Ecto repo, with the table that `Wardrik.Store.Ecto.Migration` creates:

```elixir
store = Wardrik.Store.Ecto.new(repo: MyApp.Repo)

children = [
  MyApp.Repo,
  {Wardrik.Store, store},
  {MyApp.SupportAgents, store: Wardrik.Store.scope(store, "support")},
  {MyApp.OpsAgents, store: Wardrik.Store.scope(store, "ops")}
]
```

Both runtimes keep their data in the same table, and each one reads only its own scope. Both can have an
agent with the same ID:

```elixir
support = MyApp.SupportAgents.as("maria")
ops = MyApp.OpsAgents.as("maria")

{:ok, _agent} = Wardrik.Agent.define(support, "assistant", model: "anthropic:claude-haiku-4-5")

Wardrik.Agents.list(ops)
#=> {:ok, []}
```

- You can't start two runtimes in one VM with the same store and scope, because each would take the
  other's agents and triggers. The second runtime raises `ArgumentError` when it starts.
- Start the store before the runtimes, as the example does. If a runtime starts the store, the store
  stops when that runtime stops.
- Other stores work in the same way. With `Wardrik.Store.EKV`, build one store and scope it. Don't give
  two stores the same `:data_dir`.

## Add a runtime to an app that has one

A scope hides what was stored without it. If your first runtime already has data, leave its store as it
is, and give a scope only to the runtime that you add:

```elixir
children = [
  MyApp.Repo,
  {Wardrik.Store, store},
  {MyApp.SupportAgents, store: store},
  {MyApp.OpsAgents, store: Wardrik.Store.scope(store, "ops")}
]
```

## Give each runtime a database

Runtimes that share a database also share its capacity. If one Postgres server can't keep up, or if one
runtime's data must be stored elsewhere, give each runtime an Ecto repo of its own:

```elixir
children = [
  MyApp.SupportRepo,
  MyApp.OpsRepo,
  {MyApp.SupportAgents, store: {Wardrik.Store.Ecto, repo: MyApp.SupportRepo}},
  {MyApp.OpsAgents, store: {Wardrik.Store.Ecto, repo: MyApp.OpsRepo}}
]
```

Run the migration of `Wardrik.Store.Ecto.Migration` in each repo. These runtimes need no scope, because
their stores are already different.

You can't do this with `:url`, because a VM runs at most one `Wardrik.Store.Ecto` store with a `:url`. A
second one with a different `:url` raises `ArgumentError` when it starts.

An agent can't ask an agent of another runtime, and a list shows the agents of one runtime. Your app
chooses the runtime for each request.

## Next

[Storage](storage.md) compares the stores in detail.

# Run Wardrik

> See it in action: [Crash recovery](../notebooks/durability-demo.livemd)

Configure the runtime, choose where agents are kept, and run agents on several nodes. If you haven't
run an agent yet, start with [Your first agent](getting-started.md).

Make Wardrik a module of your app, and add it to your supervision tree:

```elixir
defmodule MyApp.AgentRuntime do
  use Wardrik, otp_app: :my_app
end

children = [MyApp.AgentRuntime]
```

## Configure the runtime

Each place overrides the one before it:

```elixir
# 1. config/runtime.exs
config :my_app, MyApp.AgentRuntime,
  authorizer: {MyApp.Authorizer, []},
  resolver: {Wardrik.Resolver.Nobody, []},
  store: {Wardrik.Store.EKV, data_dir: "/var/lib/my_app"}

# 2. The supervision tree
children = [{MyApp.AgentRuntime, deployment: "production"}]

# 3. init/1, for what's only known at runtime
defmodule MyApp.AgentRuntime do
  use Wardrik, otp_app: :my_app

  @impl Wardrik
  def init(config), do: {:ok, Keyword.put(config, :vault_keys, [System.fetch_env!("WARDRIK_KEY")])}
end
```

See `Wardrik.start_link/1` for every option.

## Stores

Without `:store`, state is stored in memory and deleted when Wardrik stops.
To keep it, set `:store` to one of these:

```elixir
# On disk
store: {Wardrik.Store.EKV, data_dir: "/var/lib/my_app"}

# In your app's Postgres. Create the table with Wardrik.Store.Ecto.Migration.
store: {Wardrik.Store.Ecto, repo: MyApp.Repo}

# In a Postgres of its own, which migrates itself
store: {Wardrik.Store.Ecto, url: "postgres://user:pass@db.example.com/my_app"}

# In an S3 bucket: AWS, R2, Tigris or MinIO
store:
  {Wardrik.Store.S3,
   bucket: "my-app",
   endpoint: "https://s3.us-east-1.amazonaws.com",
   access_key_id: System.fetch_env!("S3_ACCESS_KEY_ID"),
   secret_access_key: System.fetch_env!("S3_SECRET_ACCESS_KEY")}
```

- `Wardrik.Store.Ecto` needs `:ecto_sql` and `:postgrex` in your deps, and `Wardrik.Store.S3` needs
  `:req`.
- In a cluster, EKV needs more than half the nodes up to write. Postgres and S3 need none, and the
  data outlives every node.
- To share a store with your app, build it and give it to both. The second to start it leaves it be:

```elixir
store = Wardrik.Store.EKV.new(name: MyApp.Store, data_dir: "/var/lib/my_app")

children = [{MyApp.AgentRuntime, store: store}, {Wardrik.Store, store}]
```

## Nodes

Each agent runs on one node at a time. Any node reaches it.

```elixir
scope = Wardrik.as(MyApp.AgentRuntime, "maria")

{:ok, _} = Wardrik.Agent.define(scope, "agt_assistant", model: "anthropic:claude-haiku-4-5")

Wardrik.Deployment.nodes(scope)
#=> {:ok, %Wardrik.Nodes{nodes: [%Wardrik.Node{name: "nonode@nohost", agents: 1}], asleep: 0}}

# Move an agent. Its current turn ends, so ask it again after.
Wardrik.Agent.move(scope, "agt_assistant", node: "wardrik@box2")

# Every agent reads its definition again. Returns the nodes reached.
Wardrik.Deployment.reload(scope)
#=> {:ok, ["nonode@nohost"]}
```

In IEx, `move` returns `invalid_request`: there's no `wardrik@box2`.

## Next

- [Run several runtimes](several-runtimes.md) keeps parts of your app apart in one VM.
- [Storage](storage.md) compares the stores in detail.

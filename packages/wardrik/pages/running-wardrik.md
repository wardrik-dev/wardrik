# Run Wardrik

> See it in action: [Crash recovery](../notebooks/durability-demo.livemd)

Make Wardrik a module of your app, and add it to your supervision tree:

```elixir
defmodule MyApp.AgentRuntime do
  use Wardrik, otp_app: :my_app
end

children = [MyApp.AgentRuntime]
```

## Try it in IEx

```elixir
Mix.install([{:wardrik, "~> 0.1.0"}])

# Allows everything. Your app's authorizer decides who may do what.
defmodule MyApp.AllowAll do
  @behaviour Wardrik.Authorizer
  def authorize(_request, _opts), do: :ok
end

# Every agent works for Maria.
defmodule MyApp.Agents do
  @behaviour Wardrik.Resolver
  def resolve(_request, _opts), do: {:ok, %Wardrik.Resolved{principal: Wardrik.principal("maria")}}
end

defmodule MyApp.AgentRuntime do
  use Wardrik, otp_app: :my_app
end

{:ok, _} =
  MyApp.AgentRuntime.start_link(authorizer: {MyApp.AllowAll, []}, resolver: {MyApp.Agents, []})

scope = MyApp.AgentRuntime.as("maria")
```

- Every operation takes a scope. `MyApp.AgentRuntime.as/2` is `Wardrik.as/3`.
- See [Operation authorization](access.md) for a real authorizer.

## Configure the runtime

Application integration fragments: place configuration in `config/runtime.exs` and children in your application supervisor.

Each place overrides the one before it:

```elixir
# 1. config/runtime.exs
config :my_app, MyApp.AgentRuntime,
  authorizer: {MyApp.Authorizer, []},
  resolver: {MyApp.Agents, []},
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
The following alternatives are fragments for the runtime's `:store` option.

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

## Model calls

`:model_options` applies to every agent's model calls.

```elixir
config :my_app, MyApp.AgentRuntime,
  model_options: [temperature: 0.2, receive_timeout: :timer.minutes(10)]

# Connections for streamed turns, per provider host: 8 by default.
config :req_llm, stream_pool_size: 64
```

- `:model_options` takes any `ReqLLM` option. An agent's own `model_options` merge over it.
- A definition's `model_options` take only `temperature`, `top_p`, `max_tokens`,
  `reasoning_effort` and the call's timeouts. Each call carries the provider's API key, so options
  that change where a call goes, such as `base_url`, are set only in Wardrik's options.
- Turns stream through `ReqLLM`'s own connection pool. Raise `:stream_pool_size` when many agents
  call one provider at once.
- Option changes apply from each agent's next turn.

### Hosts with only an IPv6 address

Connections use IPv4 alone by default, so a model, MCP server or webhook at a host with only an
IPv6 address fails with `nxdomain`. Some private networks give hosts only IPv6 addresses. To try
IPv6 first and then IPv4, turn on `inet6` for `ReqLLM`'s pool and for `Req`:

```elixir
config :req_llm, :finch,
  pools: %{default: [size: 64, conn_opts: [transport_opts: [inet6: true]]]}

config :req, :default_options, inet6: true
```

Wardrik's MCP connections already try IPv6 first. The daemon sets both of these for you.

### Machines that sleep or suspend

The runtime's timers count only the time that the machine runs. When a laptop sleeps or a host
suspends the machine, a trigger or a wait on a person that comes due meanwhile would run late by
the time the machine slept. Wardrik notices the clock jump when the machine wakes, and arms those
timers again from the clock, so due work runs as soon as the machine wakes.

The runtime reports clock jumps only in its `multi_time_warp` mode, the default from OTP 28. On an
earlier OTP, start the VM with `+C multi_time_warp`, for example in `rel/vm.args.eex`:

```text
+C multi_time_warp
```

## Nodes

Each agent runs on one node at a time. Any node reaches it.

```elixir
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

### Spread agents

`:agents` says where agents start:

```elixir
config :my_app, MyApp.AgentRuntime,
  agents: [max: 10_000, max_per_node: 5_000, max_memory: 80, max_cpu: 90, hibernate_after: 60]
```

- `max` is the most agents the deployment can define, awake or asleep. Defining a new agent
  beyond it returns a `Wardrik.Error` of type `:forbidden`. Defining an existing agent again still
  works. With no `max`, the deployment has no limit.

- Each new agent, and each agent a lost node ran, starts on the node with the most room under
  these limits. With none set, it starts on the node that asked.
- `max_per_node` counts agents and their conversations. A node at it takes no more, so leave room
  for a lost node's agents on the rest. A start that finds every node full fails with
  `{:capacity_limit, reason}`.
- `max_memory` and `max_cpu` are percents of the machine. Nodes on one machine read the same
  numbers, so only `max_per_node` spreads agents between them.
- Running agents stay where they are. Move one with `Wardrik.Agent.move/3`.
- `hibernate_after` is seconds idle before an agent's process compacts its memory. It wakes on the
  next message.
- Wardrik reads `:agents` as it starts. Restart it to change them.

## Agents started in code

Most agents are defined as data; see [Define agents](definitions.md). To start one with your own
modules:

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

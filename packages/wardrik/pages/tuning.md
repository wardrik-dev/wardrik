# Tune the runtime

Change how model calls are made and how agents spread over a cluster. The defaults work for most
apps, so read a section when you meet the problem it describes.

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

## Spread agents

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

## Hosts with only an IPv6 address

Connections use IPv4 alone by default, so a model, MCP server or webhook at a host with only an
IPv6 address fails with `nxdomain`. Some private networks give hosts only IPv6 addresses. To try
IPv6 first and then IPv4, turn on `inet6` for `ReqLLM`'s pool and for `Req`:

```elixir
config :req_llm, :finch,
  pools: %{default: [size: 64, conn_opts: [transport_opts: [inet6: true]]]}

config :req, :default_options, inet6: true
```

Wardrik's MCP connections already try IPv6 first. The daemon sets both of these for you.

## Machines that sleep or suspend

The runtime's timers count only the time that the machine runs. When a laptop sleeps or a host
suspends the machine, a trigger or a wait on a person that comes due meanwhile would run late by
the time the machine slept. Wardrik notices the clock jump when the machine wakes, and arms those
timers again from the clock, so due work runs as soon as the machine wakes.

The runtime reports clock jumps only in its `multi_time_warp` mode, the default from OTP 28. On an
earlier OTP, start the VM with `+C multi_time_warp`, for example in `rel/vm.args.eex`:

```text
+C multi_time_warp
```

## Next

[Testing](testing.md) tests your agents without calling a model.

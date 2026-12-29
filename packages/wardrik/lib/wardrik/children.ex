defmodule Wardrik.Children do
  @moduledoc """
  Wardrik's supervision tree, in start order. Everything needs the store, so the store is first and
  everything restarts with it.

  You start it with `Wardrik.start_link/1` or as a child of your own supervisor: see [Run
  Wardrik](running-wardrik.md).

      rest_for_one                the store, then everything else
        one_for_one Parts
          one_for_one Services    the vault, OAuth, MCP servers, tool workers, notices, failures
            rest_for_one Workers  the workers' group, this node's index of their offers, then the
                                endpoints of workers at a URL
          rest_for_one Runtime    the event log, the agents, then Followers
            one_for_one Followers triggers, the sleeper, channels, added channels, listeners,
                                delegation, the conversations' recorder, workflows

    * Agents look each service up by name when they need it, so a service restarts alone.
    * Each endpoint of `:workers` runs with its own `Task.Supervisor` and pool of connections, and
      the three restart together. The endpoints restart after the workers' group does, so that they offer their
      tools again. See `Wardrik.Workers.Endpoint`.
    * The followers subscribe to the event log as they start, so they restart with it.
    * A supervisor gives up after 3 restarts in 5 seconds, OTP's default, and its own supervisor
      restarts the group.
  """

  @doc "Returns Wardrik's children, in start order."
  @spec children(Wardrik.t()) :: [Supervisor.child_spec() | {module(), term()}]
  def children(wardrik) do
    services =
      vault(wardrik) ++
        oauth(wardrik) ++
        build_broker_children(wardrik) ++
        [
          mcp_spec(wardrik),
          workers(wardrik),
          notifier(wardrik),
          {Wardrik.FailureStore, wardrik}
        ]

    followers =
      [triggers(wardrik), {Wardrik.Operations.TriggerZones, wardrik}] ++
        channels(wardrik) ++
        [{Wardrik.Channels.Slots, wardrik}] ++
        listeners(wardrik) ++
        [
          {Wardrik.Delegation, wardrik},
          {Wardrik.Operations.Conversations.Recorder, wardrik},
          {Wardrik.Workflows.Engine, wardrik}
        ]

    runtime = [
      events(wardrik),
      agents(wardrik),
      supervisor(wardrik, Followers, followers, :one_for_one)
    ]

    parts = [
      supervisor(wardrik, Services, services, :one_for_one),
      supervisor(wardrik, Runtime, runtime, :rest_for_one)
    ]

    [{Wardrik.Store, wardrik.store}, supervisor(wardrik, Parts, parts, :one_for_one)]
  end

  defp supervisor(wardrik, part, children, strategy) do
    name = Module.concat(wardrik.name, part)
    group = {Wardrik.Children.Group, {children, name: name, strategy: strategy}}
    Supervisor.child_spec(group, id: part)
  end

  defp notifier(wardrik) do
    tasks = Wardrik.Notify.Server.tasks(wardrik.name)
    children = [{Task.Supervisor, name: tasks}, {Wardrik.Notify.Server, wardrik}]
    supervisor(wardrik, Notifier, children, :one_for_all)
  end

  defp build_broker_children(%Wardrik{broker: nil}), do: []
  defp build_broker_children(wardrik), do: [{Wardrik.Credentials.Broker, wardrik}]

  defp vault(%Wardrik{vault_keys: []}), do: []

  defp vault(wardrik) do
    [
      {Wardrik.Vault,
       name: Wardrik.vault(wardrik),
       store: wardrik.store,
       keys: wardrik.vault_keys,
       grants: wardrik.grants}
    ]
  end

  defp oauth(%Wardrik{oauth: nil}), do: []

  defp oauth(wardrik) do
    options = [
      name: Wardrik.oauth(wardrik),
      vault: Wardrik.vault(wardrik),
      store: wardrik.store,
      on_granted: {Wardrik.SignIns, :resume_waiting, [Wardrik.agents(wardrik)]},
      check: wardrik.egress
    ]

    oauth =
      wardrik.oauth
      |> Keyword.delete(:providers)
      |> Keyword.put_new(:resolver, {Wardrik.OAuth.Apps, wardrik.name})

    [{Wardrik.OAuth, options ++ oauth}]
  end

  # The deployment's servers read the deployment's secrets, each owner's server its owner's.
  @doc false
  @spec mcp_spec(Wardrik.t()) :: Supervisor.child_spec()
  def mcp_spec(%Wardrik{name: instance} = wardrik) do
    servers =
      for {name, opts} <- wardrik.mcp,
          do: {name, Keyword.put(opts, :owner, "deployment")}

    Wardrik.MCP.child_spec(
      name: Wardrik.mcp(wardrik),
      servers: servers,
      store: wardrik.store,
      check: wardrik.egress,
      secret: &Wardrik.Vault.Lookup.fetch(instance, owner: &1, name: &2, kind: :header)
    )
  end

  @doc false
  @spec start_built({module(), atom(), [term()]}) :: Supervisor.on_start()
  def start_built({module, function, args}) do
    %{start: {start_module, start_function, start_args}} = apply(module, function, args)
    apply(start_module, start_function, start_args)
  end

  defp start(spec, build), do: %{spec | start: {__MODULE__, :start_built, [build]}}

  defp events(wardrik) do
    {Wardrik.EventLog,
     name: Wardrik.events(wardrik),
     store: wardrik.store,
     deployment: wardrik.deployment,
     retention: wardrik.retention,
     sinks:
       [
         Wardrik.Notify.Server.sink(wardrik.name),
         {Wardrik.Operations.Conversations.Sink,
          server: Wardrik.Operations.Conversations.Recorder.name(wardrik.name)},
         Wardrik.Delegation.sink(wardrik.name)
       ] ++ wardrik.sinks}
  end

  defp triggers(wardrik) do
    {Wardrik.Triggers,
     [
       name: Wardrik.triggers(wardrik),
       store: wardrik.store,
       target: {Wardrik.Triggers.Agents, wardrik}
     ] ++
       wardrik.triggers}
  end

  defp workers(wardrik) do
    endpoints = Enum.map(wardrik.workers, &endpoint(wardrik, &1))

    children = [
      {Group, name: Wardrik.Workers.group(wardrik), log: false},
      {Wardrik.Workers.Index, wardrik},
      supervisor(wardrik, WorkerEndpoints, endpoints, :one_for_one)
    ]

    supervisor(wardrik, Workers, children, :rest_for_one)
  end

  defp endpoint(wardrik, endpoint) do
    children = [
      {Task.Supervisor, name: Wardrik.Workers.Endpoint.tasks(endpoint)},
      Wardrik.Workers.Endpoint.pool(endpoint),
      {Wardrik.Workers.Endpoint, endpoint}
    ]

    supervisor(wardrik, Module.concat(WorkerEndpoint, endpoint.name), children, :one_for_all)
  end

  defp channels(wardrik) do
    for {name, {module, opts}} <- wardrik.channels do
      opts
      |> Keyword.merge(
        server: Wardrik,
        wardrik: wardrik.name,
        channel: name,
        store: wardrik.store
      )
      |> module.child_spec()
      |> Supervisor.child_spec(id: {Wardrik.Channel, name})
      |> start({__MODULE__, :channel_spec, [wardrik, name, module, opts]})
    end
  end

  @doc false
  @spec channel_spec(Wardrik.t(), String.t(), module(), keyword()) :: Supervisor.child_spec()
  def channel_spec(wardrik, name, module, opts) do
    options = Wardrik.Operations.Channels.options(wardrik, name, opts)
    module.child_spec(options)
  end

  defp listeners(wardrik), do: Enum.map(wardrik.listeners, &listener(&1, wardrik.name))

  defp listener({module, opts}, name), do: {module, Keyword.put(opts, :wardrik, name)}
  defp listener(module, name), do: {module, wardrik: name}

  defp agents(wardrik) do
    {WardrikCore,
     [
       name: Wardrik.agents(wardrik),
       backend: wardrik.backend,
       configure: {Wardrik.Operations.Running, wardrik.name}
     ] ++ placement(wardrik.agents)}
  end

  defp placement(agents) do
    agents
    |> Keyword.take([:max_per_node, :max_memory, :max_cpu, :hibernate_after])
    |> Enum.map(fn
      {:max_per_node, limit} -> {:max_children, limit}
      {:hibernate_after, seconds} -> {:hibernate_after, :timer.seconds(seconds)}
      limit -> limit
    end)
  end
end

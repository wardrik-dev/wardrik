defmodule WardrikDaemon.Resolver do
  @moduledoc """
  Says what each agent gets. It's the daemon's `Wardrik.Resolver`.

    * The agent acts for its owner, from its record. An agent with no record gets nothing.
    * It shows people its record's name, unless its definition gives a `display_name`.
    * It's held to `"*"`'s policy and its org's, and their shared budgets. See `WardrikDaemon.Orgs`.
    * It reaches its owner's MCP server of each name, else the one that `WardrikDaemon.Authorizer`
      lets its owner use, else the deployment's that serves its org. It reaches notify targets,
      saved computers and saved APIs the same way. See `WardrikDaemon.OwnedComputers` and
      `WardrikDaemon.OwnedAPIs`.
    * A channel, from `config.yaml` or saved, posts its notices in the workspace its owner added
      it to, else its org's. See `WardrikDaemon.OwnedChannels`.
    * It mounts the workspaces `workspace.shared` gives it.
    * It gets its owner's shared knowledge, its org's and the deployment's.
    * An agent of an undeclared org, or whose policy is missing, isn't started.
  """

  @behaviour Wardrik.Resolver

  alias Wardrik.Error
  alias Wardrik.Principal
  alias Wardrik.Resolved
  alias Wardrik.Resolver.Request
  alias WardrikDaemon.AgentRecords
  alias WardrikDaemon.OwnedAPIs
  alias WardrikDaemon.OwnedChannels
  alias WardrikDaemon.OwnedComputers
  alias WardrikDaemon.Owners

  @impl Wardrik.Resolver
  def resolve(%Request{agent: id}, opts) do
    with {:ok, %{owner: owner, org: org} = record} <- record(opts.store, id),
         {:ok, settings} <- WardrikDaemon.Orgs.settings(org, opts) do
      {:ok,
       %Resolved{
         principal: %Principal{id: owner},
         defaults: %{"display_name" => record.name},
         policy: settings.policy,
         middleware: middleware(opts.store, org, settings.ceilings),
         servers: list_servers(opts, owner, org),
         notify: targets(opts, owner, org),
         policies: policies(opts, owner),
         capabilities: list_saved(opts, owner),
         channels: channels(opts, owner),
         workspaces: workspaces(opts.store, opts.config.workspace, record),
         knowledge: Enum.uniq([owner, org, "deployment"])
       }}
    end
  end

  @impl true
  def names(ids, opts) do
    opts.store
    |> AgentRecords.fetch_many(ids)
    |> Map.new(fn {id, record} -> {id, record.name} end)
  end

  defp record(store, id) do
    case AgentRecords.fetch(store, id) do
      {:ok, record} -> {:ok, record}
      :error -> {:error, Error.new(:not_found, "There's no agent #{id} here.")}
    end
  end

  defp middleware(_store, _org, []), do: []

  defp middleware(store, org, ceilings),
    do: [
      {Wardrik.Ceiling, {WardrikDaemon.Ceiling, %{store: store, org: org, ceilings: ceilings}}}
    ]

  defp channels(%{wardrik: wardrik, config: config}, owner) do
    saved = list_saved_channels(wardrik)
    declared = for {name, _channel} <- config.channels, do: to_string(name)

    for name <- declared ++ saved,
        workspace = find_workspace(wardrik, name, owner),
        workspace != nil,
        into: %{},
        do: {name, workspace}
  end

  @doc """
  Returns the workspace in `channel` where the agents of `owner` post, in the Wardrik named
  `wardrik`: the owner's own installation, else its org's, else the one `config.yaml` gives every
  org. Returns `nil` when there's none.
  """
  @spec find_workspace(atom(), String.t(), String.t()) :: String.t() | nil
  def find_workspace(wardrik, channel, owner) do
    [owner, Owners.org(owner), "*"]
    |> Enum.uniq()
    |> Enum.find_value(fn holder ->
      case Wardrik.Channels.list_installations(wardrik, channel: channel, owner: holder) do
        [installation | _rest] -> installation.workspace
        [] -> nil
      end
    end)
  end

  # Names are the agents' in the mounting agent's own org.
  defp workspaces(store, shared, %{org: org, name: name}) do
    for {sharer, access} <- Keyword.get(shared, :shared, %{}),
        mode = mode(access, name),
        mode != nil,
        {:ok, %{id: tree}} <- [AgentRecords.fetch_by_name(store, org, sharer)],
        into: %{},
        do: {tree, mode}
  end

  defp mode(%{write: write, read: read}, agent) do
    cond do
      agent in write -> :write
      agent in read -> :read
      true -> nil
    end
  end

  defp policies(%{wardrik: wardrik}, owner) do
    case Wardrik.Instance.fetch(wardrik) do
      {:ok, running} -> Wardrik.Operations.Policies.list_reached(running, %Principal{id: owner})
      :error -> %{}
    end
  end

  defp list_saved_channels(wardrik) do
    case Wardrik.Instance.fetch(wardrik) do
      {:ok, running} -> OwnedChannels.list_names(running)
      :error -> []
    end
  end

  defp list_saved(%{wardrik: wardrik}, owner) do
    case Wardrik.Instance.fetch(wardrik) do
      {:ok, running} -> list_reached(running, %Principal{id: owner})
      :error -> %{}
    end
  end

  defp list_reached(wardrik, principal) do
    computers = OwnedComputers.list_reached(wardrik, principal)
    apis = OwnedAPIs.list_reached(wardrik, principal)
    Map.merge(computers, apis)
  end

  @doc """
  Returns the MCP servers that `owner`'s agents in `org` reach, by name, in the shape that
  `Wardrik.Resolved`'s `:servers` takes. A server that `config.yaml` declares reaches only the orgs
  it serves. Where Wardrik isn't running, such as for the doctor, only those servers are reached.
  """
  @spec list_servers(map(), String.t(), String.t()) :: %{String.t() => String.t()}
  def list_servers(%{wardrik: wardrik, config: config}, owner, org) do
    reached =
      case Wardrik.Instance.fetch(wardrik) do
        {:ok, running} -> Wardrik.Operations.Servers.list_reached(running, %Principal{id: owner})
        :error -> Map.new(config.mcp, fn {name, _opts} -> {to_string(name), to_string(name)} end)
      end

    Map.filter(reached, fn {name, key} ->
      key != name or WardrikDaemon.Config.Orgs.serves?(config, kind: :mcp, name: name, org: org)
    end)
  end

  # A notify target config.yaml names reaches the orgs it serves alone. Where Wardrik isn't
  # running, only those are.
  defp targets(%{wardrik: wardrik, config: config}, owner, org) do
    reached =
      case Wardrik.Instance.fetch(wardrik) do
        {:ok, running} ->
          Wardrik.Operations.NotifyTargets.list_reached(running, %Principal{id: owner})

        :error ->
          config.notify
          |> Keyword.get(:targets, [])
          |> Map.new(fn {name, _target} ->
            {to_string(name), to_string(name)}
          end)
      end

    Map.filter(reached, fn
      {name, name} ->
        WardrikDaemon.Config.Orgs.serves?(config, kind: :notify, name: name, org: org)

      _added ->
        true
    end)
  end
end

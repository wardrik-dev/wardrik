defmodule WardrikDaemon.Packs.Accounts do
  @moduledoc """
  Adds each account's `gated` and `except` names to the MCP servers that the person picks for the
  account.

      %{steps: [%WardrikDaemon.Packs.Step{operation: "servers.put", name: "github"}], missing: []} =
        WardrikDaemon.Packs.Accounts.plan(
          %{"github" => %{"app" => "github", "server" => %{"gated" => ["create_*"]}}},
          owner: "acme",
          accounts: %{"github" => ["github"]},
          servers: servers,
          declared: config.mcp
        )

  A pack's account may list two settings under `server`, and the install only adds names to them:

    * `gated` lists the tools that wait for a person's approval. The install adds the account's
      names to the server's own list. A server without a `gated` setting already holds back each
      tool that isn't marked read-only, so the install leaves that server as it is. A server whose
      `gated` is `true` already holds back every tool, so the install leaves it as it is too.
    * `except` lists the tools that the agent doesn't see. The install adds the account's names
      to the server's own list.

  The install never changes any other setting of a server that the person already has. For
  example, it never changes `only` or `trusted`. `WardrikDaemon.Pack.read/1` refuses a pack whose
  account lists any other setting.

  Each server must be one that the owner's agents reach. `WardrikDaemon.Resolver` looks for each
  server in this order: the owner's own server of that name, else one that another owner lets them
  use, else one that `config.yaml` declares under `mcp`.

    * When one of the owner's servers lacks some of the names, the install saves the server again
      with `servers.put`. The install doesn't change a server that already has all of them.
    * The install doesn't change another owner's server, because the other owner's agents use it
      too, and an operation can't change a server that `config.yaml` declares. When such a server
      lacks some of the names, the install holds them back in the policy of each agent that uses
      the server instead: the agent's policy refuses each `except` name and asks a person before
      each `gated` name. The agent still sees those tools. See `held` below.
    * The install reports any other server as missing.
  """

  alias WardrikDaemon.Packs.Step

  @settings %{"gated" => :gated, "except" => :except}

  @doc """
  Returns the `servers.put` steps that add the accounts' names to the owner's servers, the
  servers that are missing, and the names that the agents' policies must hold back.

    * `held` - for each server that the install can't change, by name: the `except` names that
      the agents' policies refuse, the `gated` names that they ask a person about, and `why`,
      which says what the server lacks for when a policy can't hold them back.

  ## Options

    * `:owner` - required. Whom the pack is installed for.
    * `:accounts` - required. The servers each account uses, by account.
    * `:servers` - required. The servers saved at runtime that the owner's agents reach, in
      the shape that `servers.list` answers.
    * `:declared` - required. The servers `config.yaml` declares: `WardrikDaemon.Config`'s
      `mcp`.
  """
  @spec plan(map(), keyword()) :: %{
          steps: [Step.t()],
          missing: [String.t()],
          held: %{String.t() => %{except: [String.t()], gated: [String.t()], why: String.t()}}
        }
  def plan(slots, opts) do
    owner = Keyword.fetch!(opts, :owner)
    servers = Keyword.fetch!(opts, :servers)
    declared = Keyword.fetch!(opts, :declared)

    planned =
      opts
      |> Keyword.fetch!(:accounts)
      |> collect_wanted(slots)
      |> Enum.map(fn {name, wanted} ->
        name
        |> find_server(owner, servers, declared)
        |> plan_server(name, wanted, owner)
      end)

    %{
      steps: for({:save, step} <- planned, do: step),
      missing: for({:missing, why} <- planned, do: why),
      held: for({:hold, name, held} <- planned, into: %{}, do: {name, held})
    }
  end

  defp collect_wanted(accounts, slots) do
    pairs =
      for {slot, names} <- Enum.sort(accounts),
          name <- names,
          do: {name, read_wanted(slots, slot)}

    pairs
    |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
    |> Enum.sort()
    |> Enum.map(fn {name, wanted} -> {name, Enum.reduce(wanted, &combine/2)} end)
  end

  defp read_wanted(slots, slot) do
    slots
    |> Map.get(slot, %{})
    |> Map.get("server", %{})
    |> Map.take(Map.keys(@settings))
  end

  defp combine(wanted, combined) do
    Map.merge(combined, wanted, fn
      "gated", true, _wanted -> true
      "gated", _combined, true -> true
      "gated", false, wanted -> wanted
      "gated", combined, false -> combined
      _key, combined, wanted -> Enum.uniq(combined ++ wanted)
    end)
  end

  defp find_server(name, owner, servers, declared) do
    reached = Enum.find(servers, &(&1["name"] == name and &1["source"] == "runtime"))
    config = Enum.find(declared, fn {declared, _opts} -> to_string(declared) == name end)

    cond do
      reached != nil and reached["owner"] == owner -> {:own, reached["settings"]}
      reached != nil -> {:other, reached["owner"], reached["settings"]}
      config != nil -> {:declared, elem(config, 1)}
      true -> :none
    end
  end

  defp plan_server({:own, settings}, name, wanted, owner) do
    case add(settings, wanted) do
      ^settings ->
        :ok

      added ->
        input = Map.merge(added, %{"owner" => owner, "name" => name})
        {:save, %Step{operation: "servers.put", name: name, input: input}}
    end
  end

  defp plan_server({:other, holder, settings}, name, wanted, _owner),
    do: hold(settings, name, wanted, "#{holder}'s server")

  defp plan_server({:declared, opts}, name, wanted, _owner) do
    current = Map.new(@settings, fn {key, option} -> {key, Keyword.get(opts, option)} end)
    hold(current, name, wanted, "config.yaml's mcp.#{name}")
  end

  defp plan_server(:none, name, _wanted, _owner), do: {:missing, name}

  defp hold(current, name, wanted, holder) do
    case list_changes(current, wanted) do
      [] ->
        :ok

      changes ->
        {:hold, name,
         %{
           except: list_added(current["except"], changes),
           gated: list_gated(current["gated"], changes),
           why: "#{name} (#{holder} needs #{describe(changes)})"
         }}
    end
  end

  defp list_added(current, changes) do
    case List.keyfind(changes, "except", 0) do
      {"except", names} -> names -- List.wrap(current)
      nil -> []
    end
  end

  defp list_gated(current, changes) do
    case List.keyfind(changes, "gated", 0) do
      {"gated", true} -> ["*"]
      {"gated", names} when is_list(current) -> names -- current
      {"gated", names} -> names
      nil -> []
    end
  end

  defp list_changes(current, wanted) do
    current
    |> add(wanted)
    |> Enum.reject(fn {key, value} -> current[key] == value end)
  end

  defp add(settings, wanted) do
    Enum.reduce(wanted, settings, fn {key, names}, added ->
      case add_names(key, added[key], names) do
        nil -> added
        value -> Map.put(added, key, value)
      end
    end)
  end

  defp add_names("gated", current, _names) when current in [nil, true], do: current
  defp add_names("gated", current, false), do: current
  defp add_names("gated", _current, true), do: true
  defp add_names("gated", false, names), do: names
  defp add_names(_key, nil, names), do: names
  defp add_names(_key, current, names), do: Enum.uniq(current ++ names)

  defp describe(changes) do
    Enum.map_join(changes, "; ", fn
      {key, names} when is_list(names) -> "#{key}: #{Enum.join(names, ", ")}"
      {key, value} -> "#{key}: #{value}"
    end)
  end
end

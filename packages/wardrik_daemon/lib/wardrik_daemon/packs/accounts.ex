defmodule WardrikDaemon.Packs.Accounts do
  @moduledoc """
  Applies each account slot's `server` settings to the MCP servers the caller gives for the slot.

      %{steps: [%WardrikDaemon.Packs.Step{operation: "servers.put", name: "github"}], missing: []} =
        WardrikDaemon.Packs.Accounts.plan(
          %{"github" => %{"app" => "github", "server" => %{"gated" => ["create_*"]}}},
          owner: "acme",
          accounts: %{"github" => ["github"]},
          servers: servers,
          declared: config.mcp
        )

  Each server must be the owner's own, or one that `config.yaml` declares under `mcp`.

    * An owner's server that lacks some of the settings is saved again with `servers.put`, with
      its own settings and the slot's together. One that already has them isn't changed.
    * A server from `config.yaml` can't be changed by an operation. One that lacks some of the
      settings is reported as missing, with the settings to add to its entry.
    * A server that's neither is reported as missing.

  The slot's settings are added to the server's, never put in place of them:

    * `gated` and `except` get the slot's names added to their own. A server whose `gated` is
      `true` gates every tool already. A server without `gated` gates each tool that isn't marked
      read-only, and keeps doing so.
    * `only` keeps the names that both list. A server without `only` gets the slot's.
    * Any other setting the server has is kept, and one it doesn't have is set to the slot's.
  """

  alias WardrikDaemon.Packs.Step

  @options %{
    "gated" => :gated,
    "except" => :except,
    "only" => :only,
    "trusted" => :trusted,
    "timeout" => :timeout,
    "max_result_bytes" => :max_result_bytes,
    "cost" => :cost
  }

  @doc """
  Returns the `servers.put` steps that apply `slots`' settings, and the servers that are missing
  or that `config.yaml` must change.

  ## Options

    * `:owner` - required. Whom the pack is installed for.
    * `:accounts` - required. The servers each slot uses, by slot.
    * `:servers` - required. The owner's servers, as `servers.list` lists them.
    * `:declared` - required. The servers `config.yaml` declares, as `WardrikDaemon.Config`'s
      `mcp`.
  """
  @spec plan(map(), keyword()) :: %{steps: [Step.t()], missing: [String.t()]}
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
        |> find_server(servers, declared)
        |> plan_server(name, wanted, owner)
      end)

    %{
      steps: for({:save, step} <- planned, do: step),
      missing: for({:missing, why} <- planned, do: why)
    }
  end

  defp collect_wanted(accounts, slots) do
    pairs =
      for {slot, names} <- Enum.sort(accounts),
          name <- names,
          do: {name, get_in(slots, [slot, "server"]) || %{}}

    pairs
    |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
    |> Enum.sort()
    |> Enum.map(fn {name, settings} -> {name, Enum.reduce(settings, &merge(&2, &1))} end)
  end

  defp find_server(name, servers, declared) do
    own = Enum.find(servers, &(&1["name"] == name and &1["source"] == "runtime"))
    config = Enum.find(declared, fn {declared, _opts} -> to_string(declared) == name end)

    cond do
      own != nil -> {:own, own["settings"]}
      config != nil -> {:declared, elem(config, 1)}
      true -> :none
    end
  end

  defp plan_server({:own, settings}, name, wanted, owner) do
    case merge(settings, wanted) do
      ^settings ->
        :ok

      merged ->
        input = Map.merge(merged, %{"owner" => owner, "name" => name})
        {:save, %Step{operation: "servers.put", name: name, input: input}}
    end
  end

  defp plan_server({:declared, opts}, name, wanted, _owner) do
    current = Map.new(wanted, fn {key, _value} -> {key, read_option(opts, key)} end)
    merged = merge(current, wanted)

    case Enum.reject(merged, fn {key, value} -> current[key] == value end) do
      [] -> :ok
      changes -> {:missing, "#{name} (config.yaml's mcp.#{name} needs #{describe(changes)})"}
    end
  end

  defp plan_server(:none, name, _wanted, _owner), do: {:missing, name}

  defp read_option(opts, key) do
    case Map.fetch(@options, key) do
      {:ok, option} -> Keyword.get(opts, option)
      :error -> nil
    end
  end

  defp merge(settings, wanted) do
    Enum.reduce(wanted, settings, fn {key, value}, merged ->
      case merge_setting(key, merged[key], value) do
        nil -> merged
        value -> Map.put(merged, key, value)
      end
    end)
  end

  defp merge_setting("gated", current, _wanted) when current in [nil, true], do: current
  defp merge_setting("gated", _current, true), do: true
  defp merge_setting("gated", false, wanted), do: wanted
  defp merge_setting("gated", current, wanted), do: Enum.uniq(current ++ wanted)
  defp merge_setting("except", nil, wanted), do: wanted
  defp merge_setting("except", current, wanted), do: Enum.uniq(current ++ wanted)
  defp merge_setting("only", nil, wanted), do: wanted
  defp merge_setting("only", current, wanted), do: Enum.filter(current, &(&1 in wanted))
  defp merge_setting(_key, nil, wanted), do: wanted
  defp merge_setting(_key, current, _wanted), do: current

  defp describe(changes) do
    Enum.map_join(changes, "; ", fn
      {key, values} when is_list(values) -> "#{key}: #{Enum.join(values, ", ")}"
      {key, value} -> "#{key}: #{JSON.encode!(value)}"
    end)
  end
end

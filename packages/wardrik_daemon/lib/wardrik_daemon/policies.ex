defmodule WardrikDaemon.Policies do
  @moduledoc """
  Reads the policies in `policies/`. `policies/careful.yaml` is `policy: careful`.

  Three policies are built in, so `wardrik init` can name them without writing them, and each
  release can change them:

    * `careful` - every call of a gated tool asks a person.
    * `balanced` - the assistant makes, changes and asks its own workers without asking, even
      after reading mail or the web. Gated tools that act outside Wardrik ask a person.
    * `hands-off` - every call runs without asking, even after reading mail or the web.

  In `balanced` and `hands-off`, deleting is refused, and removing an agent, its history, a policy,
  a price or a connection asks a person. In each of the three, an agent may spend 2,000,000 tokens
  a day. A file in `policies/` with the same name replaces the built-in policy.

      allow: [web_search, linear/*]
      ask:
        github/create_*: This opens an issue on GitHub.
      deny: [shell/*]
      budget: {usd: 5.00, per: day}

  See `Wardrik.Policy`. An empty file doesn't read; write `default: allow` to allow every call.
  """

  @removals ~w(ops/agent.forget ops/agent.clear ops/policies.remove ops/prices.remove
               ops/connections.disconnect)

  @workers ~w(agent_create agent_define agent_ask agent_schedule agent_trigger_set
              agent_trigger_remove self_schedule self_trigger_set self_trigger_remove)

  @built_in ~w(careful balanced hands-off)

  @doc """
  Returns the built-in policies and each policy in `dir` by name, or the reason one doesn't read.
  A missing directory holds none.
  """
  @spec read(Path.t()) :: {:ok, %{String.t() => Wardrik.Policy.t()}} | {:error, String.t()}
  def read(dir) do
    pattern = Path.join(dir, "*.{yaml,yml}")
    read = for path <- Path.wildcard(pattern), do: {name(path), policy(path)}

    case Enum.find(read, &match?({_name, {:error, _why}}, &1)) do
      nil -> {:ok, merge_built_in(read)}
      {_name, {:error, why}} -> {:error, why}
    end
  end

  defp merge_built_in(read) do
    files = Map.new(read, fn {name, {:ok, policy}} -> {name, policy} end)

    @built_in
    |> Map.new(&decode_built_in/1)
    |> Map.merge(files)
  end

  defp decode_built_in(name) do
    {:ok, fields} =
      name
      |> build_text()
      |> YamlElixir.read_from_string()

    {:ok, policy} = Wardrik.Policy.decode(fields, name: name)
    {name, policy}
  end

  defp name(path) do
    path
    |> Path.basename()
    |> Path.rootname()
  end

  defp policy(path) do
    name = name(path)

    with {:ok, fields} <- fields(path),
         {:ok, policy} <- Wardrik.Policy.decode(fields, name: name) do
      {:ok, policy}
    else
      {:error, why} -> {:error, "#{path}: #{why}"}
    end
  end

  defp fields(path) do
    case YamlElixir.read_from_file(path) do
      {:ok, fields} when is_map(fields) and map_size(fields) > 0 -> {:ok, fields}
      {:ok, _empty} -> {:error, "is empty; a policy that allows every call says default: allow"}
      {:error, error} -> {:error, "isn't YAML: #{Exception.message(error)}"}
    end
  end

  defp build_text("careful") do
    """
    # Careful: every call of a gated tool asks a person, such as making a worker, sending mail or
    # pushing code. Reading, searching and the agent's own files run.
    budget: {tokens: 2000000, per: day}
    """
  end

  defp build_text("balanced") do
    """
    # Balanced: the assistant makes, changes and asks its own workers without asking, even after
    # reading mail or the web; each worker is held to this policy too. Gated tools that act
    # outside the deployment, such as sending mail or pushing code, ask a person. Deleting is refused, and
    # removing an agent, its history, a policy, a price or a connection asks.
    allow: #{yaml_list(@workers)}
    allow_after:
      outside: #{yaml_list(@workers)}
    deny:
      "*delete*": Deleting is left to a person.
      "*DELETE*": Deleting is left to a person.
    ask: #{yaml_list(@removals)}
    budget: {tokens: 2000000, per: day}
    """
  end

  defp build_text("hands-off") do
    """
    # Hands-off: every call runs without asking, even after reading mail or the web, except
    # deleting, and removing an agent, its history, a policy, a price or a connection, which asks.
    # The budget caps what agents spend.
    allow: ["*"]
    allow_after:
      outside: ["*"]
    deny:
      "*delete*": Deleting is left to a person.
      "*DELETE*": Deleting is left to a person.
    ask: #{yaml_list(@removals)}
    budget: {tokens: 2000000, per: day}
    """
  end

  defp yaml_list(names), do: "[#{Enum.join(names, ", ")}]"
end

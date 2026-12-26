defmodule Wardrik.Operations.Visible do
  @moduledoc false

  alias Wardrik.Definitions
  alias Wardrik.Error
  alias Wardrik.Operations.Running
  alias Wardrik.Scope

  @doc "Returns the keys of saved or defined agents, and their conversations, that `scope` may see."
  @spec keys(Scope.t(), map()) :: [Running.key()]
  def keys(scope, input) do
    scope
    |> visible(input)
    |> Enum.to_list()
  end

  @doc """
  Returns a page of the agents that `scope` may see, with the cursor of the next page. Each agent
  comes with the keys of all its conversations, the main conversation included.

  The page starts after the cursor `input["after"]` and holds at most `input["limit"]` agents.
  Without a limit, the page holds every agent. The next cursor is `nil` when no agents follow.
  """
  @spec page(Scope.t(), map()) ::
          {:ok, [{String.t(), [Running.key()]}], String.t() | nil} | {:error, Error.t()}
  def page(scope, input) do
    with {:ok, start} <- start(input["after"]) do
      agents =
        scope
        |> visible(input)
        |> Enum.chunk_by(fn {agent, _conversation} -> agent end)
        |> Enum.map(fn [{agent, _conversation} | _more] = keys -> {agent, keys} end)
        |> Enum.drop_while(fn {agent, _keys} -> start != :start and agent <= start end)

      case input["limit"] do
        nil -> {:ok, agents, nil}
        limit -> paginate(Enum.take(agents, limit + 1), limit)
      end
    end
  end

  defp visible(%Scope{wardrik: wardrik} = scope, input) do
    agents = Wardrik.agents(wardrik)
    saved = WardrikCore.list(agents)
    ids = Definitions.ids(wardrik)

    keys =
      (saved ++ Enum.map(ids, &{&1, nil}))
      |> Enum.uniq()
      |> Enum.sort()

    allowed = filter_agents(scope, input, Enum.map(keys, &elem(&1, 0)))
    Enum.filter(keys, fn {agent, _conversation} -> agent in allowed end)
  end

  defp paginate(keys, limit) when length(keys) > limit do
    page = Enum.take(keys, limit)
    {:ok, page, cursor(List.last(page))}
  end

  defp paginate(keys, _limit), do: {:ok, keys, nil}

  defp cursor({agent, _keys}) do
    [agent]
    |> JSON.encode!()
    |> Base.url_encode64(padding: false)
  end

  defp start(nil), do: {:ok, :start}

  defp start(cursor) do
    with {:ok, json} <- Base.url_decode64(cursor, padding: false),
         {:ok, [agent]} when is_binary(agent) <- JSON.decode(json) do
      {:ok, agent}
    else
      _unreadable -> {:error, Error.new(:invalid_request, "The cursor doesn't read.")}
    end
  end

  @doc "Returns the IDs of saved or defined agents that `input` names and `scope` may see."
  @spec agents(Scope.t(), map()) :: [String.t()]
  def agents(scope, input) do
    scope
    |> keys(input)
    |> Enum.map(fn {agent, _conversation} -> agent end)
    |> Enum.uniq()
  end

  @doc "Returns the logs that hold every agent `input` names, with its conversations."
  @spec logs(map()) :: Wardrik.EventLog.resources()
  def logs(%{"agents" => ids}), do: Enum.uniq(ids)

  @doc "Returns whether `input` names the agent `id`, and `scope` may see it."
  @spec visible?(Scope.t(), map(), String.t()) :: boolean()
  def visible?(scope, input, id),
    do: named?(input, id) and Wardrik.Authorizer.allows?(scope, {:agent, id})

  @doc "Returns those of the agents `ids` that `input` names and `scope` may see."
  @spec filter_agents(Scope.t(), map(), [String.t()]) :: MapSet.t(String.t())
  def filter_agents(scope, input, ids) do
    named =
      for id <- Enum.uniq(ids),
          named?(input, id),
          do: {:agent, id}

    scope
    |> Wardrik.Authorizer.filter_allowed(named)
    |> MapSet.new(fn {:agent, id} -> id end)
  end

  @doc "Returns the ID of the agent whose log holds `event`."
  @spec agent_id(map()) :: String.t()
  def agent_id(%{"agent" => agent}), do: agent

  defp named?(%{"agents" => ids}, id), do: id in ids
  defp named?(_input, _id), do: true
end

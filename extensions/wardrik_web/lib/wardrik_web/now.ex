defmodule WardrikWeb.Now do
  @moduledoc """
  Reads what an agent is doing now, for the page of the agent and the page of one of its
  conversations.

  The page of an agent covers all of the agent's conversations. For example, each call of a
  webhook trigger starts a conversation of its own, and the agent's page shows those runs and events
  too. The page of one conversation covers only that conversation.

  An input with a `"conversation"` is the page of that conversation, and an input without one is the
  page of the agent.
  """

  alias Wardrik.Scope

  @busy ~w(running parked)
  @conversations 100
  @events 100

  @doc """
  Returns `read`, the result of `agent.read` for `input`, for all of what the page covers.

    * `"status"`, `"pending"` and `"node"` are those that `agents.list` returns. A main conversation
      that crashed stays `"crashed"`, because `agents.list` doesn't return that status.
    * `"activity"` has the `"since"` of the latest event.
    * `"busy"` lists the conversations that run or wait for a person, without the main one.
    * `"cursor"` is where `follow/2` starts.
  """
  @spec read(Scope.t(), map(), map()) :: {:ok, map()} | {:error, Wardrik.Error.t()}
  def read(_scope, read, %{"conversation" => _one}), do: {:ok, Map.put(read, "busy", [])}

  def read(scope, read, %{"agent" => agent}) do
    named = %{"agents" => [agent]}
    newest = Map.merge(named, %{"order" => "newest", "limit" => 1})
    recent = %{"agent" => agent, "limit" => @conversations}

    with {:ok, %{"cursor" => cursor}} <- Scope.run(scope, "events.head", named),
         {:ok, %{"agents" => agents}} <- Scope.run(scope, "agents.list", named),
         {:ok, %{"events" => events}} <- Scope.run(scope, "events.list", newest),
         {:ok, %{"conversations" => conversations}} <-
           Scope.run(scope, "conversations.list", recent) do
      {:ok,
       agents
       |> Enum.reduce(read, &put_summary/2)
       |> Map.put("cursor", cursor)
       |> Map.put("busy", Enum.filter(conversations, &(&1["status"] in @busy)))
       |> Map.update!("activity", &put_since(&1, events))}
    end
  end

  defp put_summary(_summary, %{"status" => "crashed"} = read), do: read

  defp put_summary(summary, read),
    do: Map.merge(read, Map.take(summary, ["status", "problem", "pending", "node"]))

  defp put_since(%{"since" => since} = activity, events) do
    times = Enum.map(events, & &1["time"])
    %{activity | "since" => Enum.max([since | times])}
  end

  @doc """
  Returns one page of the events of what the page covers, the newest first.

  `cursors` holds the `"next"` of each page that the reader went back from, the last one first. An
  empty list returns the newest events.

  `"older"` is the cursor of the next page back, or `nil` when no older events remain. A page can
  hold fewer events than its limit before the log ends, because `events.list` leaves out the private
  conversations of other people. After such a page, this function reads one event further back.
  Older events remain if that read moves the cursor.
  """
  @spec list_events(Scope.t(), map(), [String.t()]) :: {:ok, map()} | {:error, Wardrik.Error.t()}
  def list_events(scope, input, cursors) do
    {operation, input} = choose_events(input)
    newest = Map.put(input, "order", "newest")

    page =
      newest
      |> Map.put("limit", @events)
      |> put_before(cursors)

    with {:ok, %{"events" => events, "next" => next} = read} <- Scope.run(scope, operation, page),
         {:ok, older} <- find_older(scope, operation, newest, {length(events), next}),
         do: {:ok, Map.put(read, "older", older)}
  end

  defp put_before(input, []), do: input
  defp put_before(input, [cursor | _newer]), do: Map.put(input, "before", cursor)

  defp find_older(_scope, _operation, _newest, {@events, next}), do: {:ok, next}

  defp find_older(scope, operation, newest, {_count, next}) do
    further = Map.merge(newest, %{"before" => next, "limit" => 1})

    with {:ok, %{"next" => reached}} <- Scope.run(scope, operation, further),
         do: {:ok, if(reached != next, do: next)}
  end

  @doc "Starts to stream the events of what the page covers, after `cursor`."
  @spec follow(Phoenix.LiveView.Socket.t(), map(), String.t() | nil) ::
          Phoenix.LiveView.Socket.t()
  def follow(socket, input, cursor) do
    {operation, input} = choose_events(input)
    WardrikWeb.Follow.start(socket, operation, put_cursor(input, cursor))
  end

  defp put_cursor(input, nil), do: input
  defp put_cursor(input, cursor), do: Map.put(input, "after", cursor)

  defp choose_events(%{"conversation" => _one} = input), do: {"agent.events", input}
  defp choose_events(%{"agent" => agent}), do: {"events.list", %{"agents" => [agent]}}
end

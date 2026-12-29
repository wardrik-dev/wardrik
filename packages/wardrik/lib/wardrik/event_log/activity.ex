defmodule Wardrik.EventLog.Activity do
  @moduledoc """
  A view of what an agent is doing now. `Wardrik.EventLog.activity/2` returns the current one.

  It's a `Wardrik.EventLog.View`. [Events](events.md) introduces events.

      %{
        "doing" => [%{"type" => "wardrik.tool_call.started", "tool" => %{"name" => "github__search_issues", "call" => %{"id" => "call_1"}}, "since" => "..."}],
        "since" => "2026-10-22T09:00:03.000000Z",
        "pending" => 1
      }

    * `"doing"` - every tool call running, oldest first. With none, the last thing the agent
      started, such as a model call. Empty once a run ends, and when the agent stops or starts again,
      but for the calls a parked run waits on: those stay until a person answers them. Each says
      `"since"` when it began, and the ID of the `"run"` it is part of.
    * `"since"` - when `"doing"` last changed.
    * `"pending"` - how many messages wait for a run.

  ## Options

    * `:since` - the starting `"since"`. Now unless set.
  """

  @behaviour Wardrik.EventLog.View

  alias Wardrik.EventLog.CloudEvent

  @salient ~w(wardrik.run.started wardrik.run.resumed wardrik.run.interrupted wardrik.message.started
              wardrik.message.retrying wardrik.step.started)
  @ended ~w(wardrik.run.completed wardrik.run.failed wardrik.run.cancelled
            wardrik.run.deadline_exceeded)
  @settled ~w(wardrik.tool_call.completed wardrik.tool_call.denied)
  @running ~w(wardrik.tool_call.started wardrik.tool_call.retrying)
  @described ~w(message step interrupts attempt attempts wait_ms)

  @impl Wardrik.EventLog.View
  def init(opts) do
    since = Keyword.get_lazy(opts, :since, &DateTime.utc_now/0)
    %{"doing" => [], "since" => DateTime.to_iso8601(since), "pending" => 0}
  end

  @impl Wardrik.EventLog.View
  def handle_event(%{"type" => type, "data" => data, "time" => time} = event, activity) do
    activity = %{activity | "pending" => max(activity["pending"] + queue(type, data), 0)}
    current = activity["doing"]

    case doing(current, type, data, event) do
      ^current -> activity
      doing -> %{activity | "doing" => doing, "since" => time}
    end
  end

  def handle_event(_event, activity), do: activity

  defp queue("wardrik.message.created", _data), do: 1

  defp queue("wardrik.run.started", %{"run" => run}),
    do: -length(Map.get(run, "message_ids", []))

  defp queue("wardrik.run.cancelled", %{"dropped" => dropped}), do: -dropped
  defp queue(_type, _data), do: 0

  defp doing(_doing, type, _data, _event) when type in @ended, do: []

  defp doing(doing, "wardrik.agent.stopped", _data, _event), do: list_parked(doing)

  defp doing(doing, "wardrik.agent.started", %{"status" => "parked"}, _event),
    do: list_parked(doing)

  defp doing(_doing, "wardrik.agent.started", _data, _event), do: []

  defp doing(doing, type, data, event) when type in @running do
    call =
      type
      |> describe(data)
      |> Map.put("since", event["time"])
      |> Map.put("run", CloudEvent.trace_id(event))

    if calls?(doing),
      do: Enum.reject(doing, &same_call?(&1, data)) ++ [call],
      else: [call]
  end

  defp doing(doing, type, data, _event) when type in @settled do
    with true <- calls?(doing),
         [_running | _rest] = running <- Enum.reject(doing, &same_call?(&1, data)) do
      running
    else
      _settled -> [describe(type, data)]
    end
  end

  defp doing(_doing, type, data, event) when type in @salient do
    salient =
      type
      |> describe(data)
      |> Map.put("since", event["time"])
      |> Map.put("run", CloudEvent.trace_id(event))

    [salient]
  end

  defp doing(doing, _type, _data, _event), do: doing

  defp list_parked(doing), do: Enum.filter(doing, &(&1["type"] == "wardrik.run.interrupted"))

  defp calls?([_call | _calls] = doing),
    do: Enum.all?(doing, &(&1["type"] in @running))

  defp calls?([]), do: false

  defp same_call?(running, %{"tool" => %{"call" => %{"id" => id}}}),
    do: running["tool"]["call"]["id"] == id

  defp describe(type, %{"tool" => tool} = data) do
    type
    |> describe(Map.delete(data, "tool"))
    |> Map.put("tool", tool_ref(tool))
  end

  defp describe(type, data) do
    data
    |> Map.take(@described)
    |> Map.put("type", type)
  end

  defp tool_ref(%{"name" => name, "call" => %{"id" => id}}),
    do: %{"name" => name, "call" => %{"id" => id}}
end

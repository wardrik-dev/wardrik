defmodule Wardrik.DecisionLog do
  @moduledoc """
  A view of the tool calls that an agent's policies decided, newest first.

  [Policies](policies.md) introduces policies, and [Events](events.md) introduces the events that
  this view reads.

      {decisions, _cursor} = Wardrik.EventLog.view(MyApp.Events, "agt_1", Wardrik.DecisionLog)
      decisions.calls
      #=> [%Wardrik.Policy.Record{name: "shell__exec", decision: %Wardrik.Policy.Decision{...}}, ...]

  Each call is a `Wardrik.Policy.Record`, with the judge's answers about it. Give the calls to
  `Wardrik.Policy.replay/2` to see what an edited policy would decide.

    * `:calls` - the newest calls, up to `:limit`.
    * `:skipped` - how many calls an older release recorded. Those releases recorded only the
      decision, without the call's arguments, so the calls can't be replayed.

  ## Options

    * `:limit` - how many of the newest calls to keep. `500` unless set.
  """
  @behaviour Wardrik.EventLog.View

  alias Wardrik.EventLog.CloudEvent
  alias Wardrik.Policy.Decision
  alias Wardrik.Policy.Record

  defstruct calls: [], skipped: 0, answers: %{}, limit: 500

  @type t() :: %__MODULE__{
          calls: [Record.t()],
          skipped: non_neg_integer(),
          answers: %{String.t() => %{String.t() => float()}},
          limit: pos_integer()
        }

  @impl Wardrik.EventLog.View
  def init(opts), do: struct!(__MODULE__, Keyword.take(opts, [:limit]))

  @impl Wardrik.EventLog.View
  def handle_event(
        %{
          "type" => "wardrik.evaluation.completed",
          "parentspanid" => parent,
          "data" => %{"answers" => answers, "questions" => questions}
        },
        decisions
      ) do
    by_question =
      for {name, text} <- questions,
          Map.has_key?(answers, name),
          into: %{},
          do: {text, answers[name]}

    %{decisions | answers: Map.put(decisions.answers, parent, by_question)}
  end

  def handle_event(
        %{"type" => "wardrik.tool_call.decided", "data" => %{"labels" => _labels}} = event,
        decisions
      ) do
    span = CloudEvent.span_id(event)
    {answers, waiting} = Map.pop(decisions.answers, span, %{})
    call = read_call(event, answers)
    calls = Enum.take([call | decisions.calls], decisions.limit)
    %{decisions | calls: calls, answers: waiting}
  end

  def handle_event(%{"type" => "wardrik.tool_call.decided"}, decisions),
    do: %{decisions | skipped: decisions.skipped + 1}

  def handle_event(_event, decisions), do: decisions

  defp read_call(%{"time" => time, "data" => data}, answers) do
    %{"tool" => %{"name" => name, "call" => call}} = data

    %Record{
      id: call["id"],
      name: name,
      time: time,
      decision: read_decision(data["decision"]),
      arguments: read_arguments(call),
      resources: data["resources"],
      annotations: read_annotations(data["annotations"]),
      labels: data["labels"],
      answers: answers,
      truncated: Map.get(call, "truncated", false)
    }
  end

  defp read_decision(decision) do
    %Decision{
      effect: String.to_existing_atom(decision["effect"]),
      cause: String.to_existing_atom(decision["cause"]),
      message: decision["message"],
      rule: decision["rule"],
      policy: decision["policy"]
    }
  end

  defp read_arguments(%{"arguments" => %{} = arguments}), do: arguments
  defp read_arguments(_call), do: %{}

  defp read_annotations(annotations),
    do: Map.new(annotations, fn {name, true} -> {String.to_existing_atom(name), true} end)
end

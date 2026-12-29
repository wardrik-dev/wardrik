defmodule Wardrik.Policy.Replay do
  @moduledoc """
  The result of `Wardrik.Policy.replay/2`: what an edited policy would decide about past tool
  calls.

  Use it to check a change to a policy before you make the change. [Policies](policies.md)
  introduces policies.

    * `:changed` - a `Wardrik.Policy.Replay.Change` for each call whose effect would change.
    * `:unchanged` - how many calls would have the same effect.
    * `:unanswered` - each `Wardrik.Policy.Record` that needs a judge answer the log doesn't
      have, such as an answer to a new question.
  """

  alias Wardrik.Policy
  alias Wardrik.Policy.Judge
  alias Wardrik.Policy.Record
  alias Wardrik.Policy.Replay.Change

  defstruct changed: [], unchanged: 0, unanswered: []

  @type t() :: %__MODULE__{
          changed: [Change.t()],
          unchanged: non_neg_integer(),
          unanswered: [Record.t()]
        }

  @doc false
  @spec build([Policy.t()], [Record.t()]) :: t()
  def build(policies, records) do
    replay =
      Enum.reduce(records, %__MODULE__{}, fn call, replay ->
        policies
        |> decide(call)
        |> add(replay, call)
      end)

    %{replay | changed: Enum.reverse(replay.changed), unanswered: Enum.reverse(replay.unanswered)}
  end

  defp decide(policies, call) do
    case find_unanswered(policies, call) do
      [] -> {:decided, explain(policies, call)}
      _questions -> decide_by_rules(policies, call)
    end
  end

  defp find_unanswered(policies, call) do
    policies
    |> Enum.flat_map(&list_questions(&1, call.name))
    |> Enum.reject(&Map.has_key?(call.answers, &1))
  end

  defp list_questions(%Policy{judge: nil}, _name), do: []
  defp list_questions(%Policy{judge: judge}, name), do: Judge.questions_for(judge, name)

  defp decide_by_rules(policies, call) do
    decision =
      policies
      |> Enum.map(&%{&1 | judge: nil})
      |> explain(call)

    if decision.effect == :deny, do: {:decided, decision}, else: :unanswered
  end

  defp explain(policies, call) do
    evaluate = fn _model, _state, questions ->
      probabilities = Enum.map(questions, &Map.fetch!(call.answers, &1))
      {:ok, probabilities, %{}}
    end

    Policy.explain(policies, call.name,
      arguments: call.arguments,
      resources: call.resources,
      annotations: call.annotations,
      labels: call.labels,
      evaluate: evaluate
    )
  end

  defp add(:unanswered, replay, call), do: %{replay | unanswered: [call | replay.unanswered]}

  defp add({:decided, decision}, replay, call) do
    if decision.effect == call.decision.effect do
      %{replay | unchanged: replay.unchanged + 1}
    else
      change = %Change{record: call, decision: decision}
      %{replay | changed: [change | replay.changed]}
    end
  end
end

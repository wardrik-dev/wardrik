defmodule Wardrik.Policy.Decision do
  @moduledoc """
  A policy's decision about one tool call, with the rule that made it. `Wardrik.Policy.explain/3`
  returns it.

  [Policies](policies.md) introduces policies and shows how to explain a decision.

    * `:effect` - `:allow`, `:ask` or `:deny`.
    * `:message` - the prompt or refusal. `nil` for an allow.
    * `:rule` - the rule that decided, for a `:rule` or `:label` cause.
    * `:policy` - the deciding policy's name.
    * `:measurements` - what a judge's model call used.
    * `:cause` - one of:
      * `:rule` - a rule named the call.
      * `:no_rule` - `default` decided.
      * `:judge` - the judge decided.
      * `:budget` - a model call reached the budget.
      * `:label` - a rule allowed a gated call, but the run had read labelled content.
      * `:tool` - the tool asked a person to confirm the call. See `Wardrik.Tool.Confirmation`.
      * `:app` - an app policy that a worker serves asked a person about the call, or refused it.
        See `Wardrik.Workers.Policies`.
  """

  @enforce_keys [:effect, :cause]
  defstruct [:effect, :message, :rule, :policy, :cause, measurements: %{}]

  @type t() :: %__MODULE__{
          effect: :allow | :ask | :deny,
          message: String.t() | nil,
          rule: String.t() | nil,
          policy: String.t() | nil,
          cause: :rule | :no_rule | :judge | :budget | :label | :tool | :app,
          measurements: %{optional(term()) => number()}
        }

  @doc """
  Returns the strictest decision, with all their measurements summed. An empty list allows.

  On a tie, a rule or judge beats a default.
  """
  @spec strictest([t()]) :: t()
  def strictest([]), do: %__MODULE__{effect: :allow, cause: :no_rule}

  def strictest(decisions),
    do: %{Enum.min_by(decisions, &rank/1) | measurements: measure(decisions)}

  @doc "Ranks an effect: `0` for `:deny`, `1` for `:ask`, `2` for `:allow`."
  @spec strictness(:allow | :ask | :deny) :: 0..2
  def strictness(:deny), do: 0
  def strictness(:ask), do: 1
  def strictness(:allow), do: 2

  @doc false
  @spec outcome(t()) :: Wardrik.Policy.decision()
  def outcome(%__MODULE__{effect: :allow}), do: :allow
  def outcome(%__MODULE__{effect: effect, message: message}), do: {effect, message}

  defp measure(decisions) do
    Enum.reduce(decisions, %{}, fn decision, measured ->
      Map.merge(measured, decision.measurements, fn _key, one, other -> one + other end)
    end)
  end

  defp rank(decision), do: {strictness(decision.effect), decision.cause == :no_rule}
end

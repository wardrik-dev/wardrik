defmodule Wardrik.Policy.Record do
  @moduledoc """
  A tool call that a policy decided, with the data the decision used, as the agent's log recorded
  it. `Wardrik.Policy.replay/2` decides the call again and compares the two decisions.

  `Wardrik.DecisionLog` reads these from a log.

    * `:id` - the tool call's ID.
    * `:name` - the tool's name.
    * `:time` - when the call was decided, as an ISO 8601 string.
    * `:decision` - the `Wardrik.Policy.Decision` the policy made.
    * `:arguments` - the call's arguments. `%{}` when the log shortened them to one piece of text.
    * `:resources` - what the call acts on, such as file paths.
    * `:annotations` - the tool's annotations that were `true`, as `%{read_only: true}`.
    * `:labels` - the labels of content the agent had read in that turn, such as `"outside"`.
    * `:answers` - the judge's answer to each question it asked about the call, by the question's
      text.
    * `:truncated` - `true` when the log shortened the call's arguments.
  """

  alias Wardrik.Policy.Decision

  @enforce_keys [:id, :name, :time, :decision]
  defstruct [
    :id,
    :name,
    :time,
    :decision,
    arguments: %{},
    resources: [],
    annotations: %{},
    labels: [],
    answers: %{},
    truncated: false
  ]

  @type t() :: %__MODULE__{
          id: String.t(),
          name: String.t(),
          time: String.t(),
          decision: Decision.t(),
          arguments: map(),
          resources: [String.t()],
          annotations: %{atom() => true},
          labels: [String.t()],
          answers: %{String.t() => float()},
          truncated: boolean()
        }
end

defmodule Wardrik.Notify.Route do
  @moduledoc """
  One entry of an agent's `notify`: the target that its notices go to (`:to`), the kinds of notice
  to send (`:on`), and the check that a finished run must pass to be sent (`:judge`).
  `Wardrik.Notify.routes/1` reads them from a definition.

  `Wardrik.Notify` introduces notices, and [Approvals](approvals.md) shows how a person decides a
  call that they were notified about.
  """

  @enforce_keys [:to, :on]
  defstruct [:to, :on, :judge]

  @typedoc "A judge's question, the probability that sends, and the model that answers."
  @type judge() :: %{question: String.t(), send: float(), model: String.t()}

  @type t() :: %__MODULE__{
          to: [String.t()],
          on: [Wardrik.Notice.kind()],
          judge: judge() | nil
        }
end

defmodule Wardrik.Workflow.Result do
  @moduledoc """
  How a step ended: `:success` or `:failure`, its `outputs` by name, the Markdown `summary` it
  wrote for people, and its `log`, what it printed or why it failed.

  An agent step's `usage` holds the tokens and cost of the agent's runs in three fields:
  `"input_tokens"`, `"output_tokens"` and `"micro_usd"`. Other steps leave it `nil`.
  """

  @enforce_keys [:status]
  defstruct [:status, :usage, outputs: %{}, summary: "", log: ""]

  @type t() :: %__MODULE__{
          status: :success | :failure,
          outputs: %{String.t() => term()},
          summary: String.t(),
          log: String.t(),
          usage: %{String.t() => non_neg_integer()} | nil
        }

  @doc "Returns a failed result whose log is `why`."
  @spec failure(String.t()) :: t()
  def failure(why), do: %__MODULE__{status: :failure, log: why}
end

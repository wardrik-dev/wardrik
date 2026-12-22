defmodule Wardrik.Workflow.Result do
  @moduledoc """
  How a step ended: `:success` or `:failure`, its `outputs` by name, the Markdown `summary` it
  wrote for people, and its `log`, what it printed or why it failed.
  """

  @enforce_keys [:status]
  defstruct [:status, outputs: %{}, summary: "", log: ""]

  @type t() :: %__MODULE__{
          status: :success | :failure,
          outputs: %{String.t() => term()},
          summary: String.t(),
          log: String.t()
        }

  @doc "Returns a failed result whose log is `why`."
  @spec failure(String.t()) :: t()
  def failure(why), do: %__MODULE__{status: :failure, log: why}
end

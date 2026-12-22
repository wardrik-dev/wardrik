defmodule Wardrik.Workflows.StepRun do
  @moduledoc """
  How a step of a job ran.

    * `outcome` - how it ended: `:success`, `:failure` or `:skipped`.
    * `conclusion` - the same, except `:success` for a failure that `continue-on-error` let pass.
    * `outputs`, `summary` and `log` - as in `Wardrik.Workflow.Result`.
  """

  @enforce_keys [:id, :name, :outcome, :conclusion]
  defstruct [:id, :name, :outcome, :conclusion, outputs: %{}, summary: "", log: ""]

  @type status() :: :success | :failure | :skipped

  @type t() :: %__MODULE__{
          id: String.t(),
          name: String.t(),
          outcome: status(),
          conclusion: status(),
          outputs: %{String.t() => term()},
          summary: String.t(),
          log: String.t()
        }
end

defmodule Wardrik.Runner.Result do
  @moduledoc """
  The result of a `Wardrik.Runner.Step`: its exit status, what it printed and its outputs.

  `c:Wardrik.Runner.run/2` returns it. [Run workflows](https://hexdocs.pm/wardrik/workflows.html)
  introduces workflows and their steps.

    * `status` - the script's exit status. `0` means it succeeded.
    * `output` - what the script wrote to stdout and stderr. A runner may leave out the middle of
      long output.
    * `outputs` - what the script wrote to `$WARDRIK_OUTPUT`, by name.
    * `summary` - the Markdown the script wrote to `$WARDRIK_SUMMARY`.
  """

  @enforce_keys [:status, :output, :outputs, :summary]
  defstruct @enforce_keys

  @type t() :: %__MODULE__{
          status: non_neg_integer(),
          output: String.t(),
          outputs: %{String.t() => String.t()},
          summary: String.t()
        }
end

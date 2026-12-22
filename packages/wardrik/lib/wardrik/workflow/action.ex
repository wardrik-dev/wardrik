defmodule Wardrik.Workflow.Action do
  @moduledoc """
  What a workflow step does, such as `Wardrik.Workflow.Shell` for `run:` and
  `Wardrik.Workflow.Ask` for `agent:`. Each action owns some of a step's keys.
  """

  @doc "The keys of a step that belong to the action. The first one marks a step as the action's."
  @callback keys() :: [String.t(), ...]

  @doc """
  Reads the action from a step's fields.

  ## Options

    * `:contexts` - the contexts its expressions may name.
    * `:at` - where the step is, for messages, as `jobs.test.steps[0]`.
  """
  @callback decode(fields :: map(), opts :: [contexts: [String.t()], at: String.t()]) ::
              {:ok, struct()} | {:error, String.t()}
end

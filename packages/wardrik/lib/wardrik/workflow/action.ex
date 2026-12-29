defmodule Wardrik.Workflow.Action do
  @moduledoc """
  What a workflow step does, such as `Wardrik.Workflow.Shell` for `run:`,
  `Wardrik.Workflow.Ask` for `agent:` and `Wardrik.Workflow.Call` for `uses:`. Each action owns
  some of a step's keys. The first key marks a step as the action's, unless another action that
  the step names owns that key too.

  A step is one item in a `Wardrik.Workflow.Job`. To write a workflow with the built-in actions,
  read [Run workflows](workflows.md).
  """

  @doc "The keys of a step that belong to the action. The first one marks a step as the action's."
  @callback keys() :: [String.t(), ...]

  @doc """
  Reads the action from a step's fields.

  ## Options

    * `:contexts` - the contexts its expressions may name.
    * `:at` - where the step is, for messages, such as `jobs.test.steps[0]`.
  """
  @callback decode(fields :: map(), opts :: [contexts: [String.t()], at: String.t()]) ::
              {:ok, struct()} | {:error, String.t()}

  @doc """
  Runs the action once. A failure is a `Wardrik.Workflow.Result` with status `:failure` and the
  reason in its `log`. Raise only for a bug: the job fails with what was raised.
  """
  @callback run(action :: struct(), Wardrik.Workflow.Attempt.t()) :: Wardrik.Workflow.Result.t()
end

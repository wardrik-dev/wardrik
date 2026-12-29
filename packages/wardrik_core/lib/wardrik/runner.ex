defmodule Wardrik.Runner do
  @moduledoc """
  Runs the shell commands of a workflow on a machine that you choose. Implement this behaviour
  when commands should run somewhere that Wardrik doesn't support yet.

  A workflow is a list of jobs, like a CI pipeline, and a runner does what a CI service's runner
  does: it takes one step's script, runs it, and returns the exit status and the output. The key
  `runs-on` of a job names the runner. `Wardrik.Runner.Local`, in the `wardrik` package, runs
  commands on the same machine as your app, and `WardrikComputer.Runner` runs them in computers.
  [Run workflows](https://hexdocs.pm/wardrik/workflows.html) introduces workflows.

      defmodule MyApp.Runner do
        @behaviour Wardrik.Runner

        @impl true
        def run(%Wardrik.Runner.Step{} = step, _opts) do
          directory = "/tmp/steps/" <> step.key
          script = Wardrik.Runner.Script.build(step, directory)
          {text, status} = MyApp.Machines.exec(step.machine, script, step.env, step.timeout)
          written = MyApp.Machines.read(step.machine, directory <> "/output")
          summary = MyApp.Machines.read(step.machine, directory <> "/summary")
          outputs = Wardrik.Runner.Script.read_outputs(written)
          {:ok, %Wardrik.Runner.Result{status: status, output: text, outputs: outputs, summary: summary}}
        end

        @impl true
        def release(machine, _opts), do: MyApp.Machines.delete(machine)
      end

    * A step's `machine` names where it runs. Every step of a workflow run whose job names the
      same runner gets the same `machine`, so the steps share their files.
    * A step's `key` is unique to one attempt at the step. A runner that is given a key it already
      ran waits for that command, or returns its result, instead of running it again.
    * A step's script writes outputs as `name=value` lines to the file in `$WARDRIK_OUTPUT`, and
      Markdown for people to read to the file in `$WARDRIK_SUMMARY`. `Wardrik.Runner.Script`
      builds a script that sets both, and reads the outputs.
    * A step that exits with a status other than `0` is a `Wardrik.Runner.Result`, not an error.
      Return `{:error, message}` when the step couldn't run, or didn't finish within its
      `timeout`.
  """

  alias Wardrik.Runner.Result
  alias Wardrik.Runner.Step

  @typedoc "A runner and its options."
  @type entry() :: {module(), opts :: term()}

  @doc "Runs the step on its machine, creating the machine if it doesn't exist, and waits for it."
  @callback run(Step.t(), opts :: term()) :: {:ok, Result.t()} | {:error, String.t()}

  @doc "Deletes the machine and its files. Returns `:ok` if there's none."
  @callback release(machine :: String.t(), opts :: term()) :: :ok | {:error, String.t()}

  @doc "Runs `step` with the runner `entry`."
  @spec run(entry(), Step.t()) :: {:ok, Result.t()} | {:error, String.t()}
  def run({module, opts}, %Step{} = step), do: module.run(step, opts)

  @doc "Deletes the machine `machine` of the runner `entry`."
  @spec release(entry(), String.t()) :: :ok | {:error, String.t()}
  def release({module, opts}, machine), do: module.release(machine, opts)
end

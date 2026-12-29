defmodule Wardrik.Workflow.Shell do
  @moduledoc """
  A step that runs a shell script, written as `run:`.

  It's one kind of step in a `Wardrik.Workflow`. The job's `runs-on` names the `Wardrik.Runner`
  that runs the script. [Run workflows](workflows.md) introduces steps.

      - name: Test
        run: mix test
        working-directory: app
        env:
          MIX_ENV: test

    * The script runs with `bash -e -o pipefail`, or `sh -e` where there's no `bash`, so the first
      command that fails stops it.
    * The script can't hold `${{ }}`, so no value can change what the script runs. Give it values
      in `env`, and read them as `$NAME`.
    * `working-directory` is where the script starts, relative to the runner's own directory.
    * The script writes outputs as `name=value` lines to the file in `$WARDRIK_OUTPUT`, and
      Markdown for people to read to the file in `$WARDRIK_SUMMARY`. See `Wardrik.Runner.Script`.
  """

  @behaviour Wardrik.Workflow.Action

  alias Wardrik.Runner.Result, as: Finished
  alias Wardrik.Runner.Step
  alias Wardrik.Workflow.Attempt
  alias Wardrik.Workflow.Fields
  alias Wardrik.Workflow.Result

  @enforce_keys [:script]
  defstruct [:script, :directory]

  @type t() :: %__MODULE__{script: String.t(), directory: String.t() | nil}

  @impl Wardrik.Workflow.Action
  def keys, do: ["run", "working-directory"]

  @impl Wardrik.Workflow.Action
  def decode(fields, opts) do
    where = Keyword.fetch!(opts, :at)

    with {:ok, script} <- fetch_script(fields, where),
         {:ok, directory} <- Fields.fetch_text(fields, "working-directory", where),
         do: {:ok, %__MODULE__{script: script, directory: directory}}
  end

  @impl Wardrik.Workflow.Action
  def run(%__MODULE__{} = shell, %Attempt{} = attempt) do
    step = %Step{
      key: attempt.key,
      machine: attempt.machine,
      script: shell.script,
      directory: shell.directory,
      env: attempt.env,
      timeout: attempt.timeout
    }

    attempt.runner
    |> Wardrik.Runner.run(step)
    |> conclude()
  end

  defp conclude({:ok, %Finished{status: 0} = finished}) do
    %Result{
      status: :success,
      outputs: finished.outputs,
      summary: finished.summary,
      log: finished.output
    }
  end

  defp conclude({:ok, %Finished{} = finished}) do
    %Result{
      status: :failure,
      outputs: finished.outputs,
      summary: finished.summary,
      log: finished.output <> "\nThe script ended with exit status #{finished.status}."
    }
  end

  defp conclude({:error, why}), do: Result.failure(why)

  defp fetch_script(%{"run" => script}, where) when is_binary(script) do
    if String.contains?(script, "${{"),
      do:
        {:error,
         "#{where}.run can't hold ${{ }}. Give the step the value in env, and read it as $NAME"},
      else: {:ok, script}
  end

  defp fetch_script(_fields, where), do: {:error, "#{where}: run is a script given as text"}
end

defmodule WardrikComputer.Runner do
  @moduledoc """
  Runs workflow steps in computers. Each machine gets a computer of its own, made from one
  template.

      {WardrikComputer.Runner, name: MyApp.Computers, template: :app}

    * Every step of one machine runs in the same computer, so later steps see the files that
      earlier steps wrote.
    * A step starts in the template's `directory`, or in the step's `directory` relative to it.
    * A step runs once for each `key`, as `WardrikComputer.Job` runs a command. If Wardrik
      restarts while a step runs, running the step again waits for the same command.
    * `release/2` deletes the computer. A computer that isn't released is deleted when it's
      unused for the `:unused` time, as other computers are.
    * The template's `secrets` aren't given to steps. Give a step what it needs in its `env`.

  ## Options

    * `:name` - required. The `WardrikComputer` name.
    * `:template` - required. The name of the template that computers start from.
  """

  @behaviour Wardrik.Runner

  alias Wardrik.Runner.Result
  alias Wardrik.Runner.Script
  alias Wardrik.Runner.Step
  alias WardrikComputer.Command
  alias WardrikComputer.Computer
  alias WardrikComputer.Job
  alias WardrikComputer.Output

  @read_timeout :timer.seconds(30)

  @impl Wardrik.Runner
  def run(%Step{} = step, opts) do
    %{adapter: {module, adapter_opts} = adapter, template: template} =
      WardrikComputer.read_runner(opts)

    computer = Computer.for_machine(step.machine, template)
    steps = "/tmp/wardrik-steps/" <> Computer.digest(step.key)

    job = %Job{
      key: Computer.digest({:step, step.key}),
      script: Script.build(step, steps),
      directory: template.directory,
      timeout: step.timeout,
      env: step.env
    }

    with :ok <- module.open(computer, adapter_opts) do
      job
      |> Job.run(computer.id, adapter)
      |> conclude(computer.id, steps, adapter)
    end
  end

  @impl Wardrik.Runner
  def release(machine, opts) do
    %{adapter: {module, adapter_opts}, template: template} = WardrikComputer.read_runner(opts)
    computer = Computer.for_machine(machine, template)
    module.delete(computer.id, adapter_opts)
  end

  defp conclude({:finished, %Output{status: status, text: text}}, id, steps, adapter) do
    with {:ok, written, summary} <- read_files(id, steps, adapter) do
      outputs = Script.read_outputs(written)
      {:ok, %Result{status: status, output: text, outputs: outputs, summary: summary}}
    end
  end

  defp conclude({:expired, text}, _id, _steps, _adapter),
    do: {:error, "The step was stopped at its timeout. It wrote:\n\n#{text}"}

  defp conclude({:lost, text}, _id, _steps, _adapter),
    do:
      {:error,
       "The computer restarted while the step ran, so it didn't finish. It wrote:\n\n#{text}"}

  defp conclude({:error, message}, _id, _steps, _adapter), do: {:error, message}

  defp read_files(id, steps, {module, opts}) do
    script = "cat '#{steps}/output'; printf '\\000'; cat '#{steps}/summary'"
    command = %Command{argv: Command.shell(script), timeout: @read_timeout}

    case module.run(id, command, opts) do
      {:ok, %Output{status: 0, text: text}} -> split_files(text)
      {:ok, %Output{text: text}} -> {:error, "The step's outputs couldn't be read: #{text}"}
      {:error, message} -> {:error, message}
    end
  end

  defp split_files(text) do
    [written, summary] = String.split(text, <<0>>, parts: 2)
    {:ok, written, summary}
  end
end

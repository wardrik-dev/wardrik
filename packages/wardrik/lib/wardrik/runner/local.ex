defmodule Wardrik.Runner.Local do
  @moduledoc """
  Runs workflow steps on this machine, each workflow run's steps in a directory of their own.

  It's a `Wardrik.Runner`, which runs the `run:` steps of a `Wardrik.Workflow`. [Run
  workflows](workflows.md) introduces workflows and steps.

      {Wardrik.Runner.Local, root: "/var/lib/myapp/runs"}

    * Each `machine` gets the directory `root/MACHINE`. `release/2` deletes it.
    * A step starts with an empty environment: only `PATH`, `HOME` (the machine's directory) and
      the step's `env`. Nothing from the environment Wardrik runs in reaches it.
    * A step runs as the user Wardrik runs as, with that user's access to files and the network.
      Give a local runner only to workflows written by people who may run commands as that user.
    * A step that runs longer than its `timeout` is stopped, and the step is an error.
    * A step whose `key` already finished returns the same result without running again. A step
      that was running when Wardrik stopped runs again.
    * Steps need `timeout` from GNU coreutils, or a command with the same options, on `PATH`.

  ## Options

    * `:root` - the directory that holds the machines' directories. Required.
    * `:path` - `PATH` for each step. `"/usr/local/bin:/usr/bin:/bin"` by default.
  """

  @behaviour Wardrik.Runner

  alias Wardrik.Runner.Result
  alias Wardrik.Runner.Script
  alias Wardrik.Runner.Step

  @default_path "/usr/local/bin:/usr/bin:/bin"
  @kept_bytes 60_000
  @timed_out 124

  @impl Wardrik.Runner
  def run(%Step{} = step, opts) do
    machine = machine_directory(step.machine, opts)
    key = digest(step.key)
    steps = Path.join([machine, ".wardrik", key])

    stored =
      steps
      |> Path.join("result.json")
      |> File.read()

    case stored do
      {:ok, json} -> {:ok, decode_result(json)}
      {:error, _reason} -> start(step, machine, steps, opts)
    end
  end

  @impl Wardrik.Runner
  def release(machine, opts) do
    directory = machine_directory(machine, opts)

    case File.rm_rf(directory) do
      {:ok, _removed} -> :ok
      {:error, reason, path} -> {:error, "#{path} wasn't deleted: #{:file.format_error(reason)}"}
    end
  end

  defp start(step, machine, steps, opts) do
    File.mkdir_p!(machine)
    script = Script.build(step, steps)

    seconds =
      step.timeout
      |> div(1000)
      |> max(1)

    environment = build_environment(step, machine, opts)

    argv =
      ["-i" | environment] ++ ["timeout", "--kill-after=10", "#{seconds}", "sh", "-c", script]

    {text, status} = System.cmd("env", argv, cd: machine, stderr_to_stdout: true)
    conclude(status, text, steps)
  end

  defp conclude(@timed_out, text, _steps),
    do: {:error, "The step was stopped at its timeout. It wrote:\n\n#{keep_end(text)}"}

  defp conclude(status, text, steps) do
    written = read_file(steps, "output")
    summary = read_file(steps, "summary")

    result = %Result{
      status: status,
      output: keep_end(text),
      outputs: Script.read_outputs(written),
      summary: summary
    }

    steps
    |> Path.join("result.json")
    |> File.write!(encode_result(result))

    {:ok, result}
  end

  defp build_environment(step, machine, opts) do
    path = Keyword.get(opts, :path, @default_path)
    base = %{"PATH" => path, "HOME" => machine}

    base
    |> Map.merge(step.env)
    |> Enum.map(fn {name, value} -> "#{name}=#{value}" end)
  end

  defp read_file(directory, name) do
    read =
      directory
      |> Path.join(name)
      |> File.read()

    case read do
      {:ok, text} -> text
      {:error, _reason} -> ""
    end
  end

  defp keep_end(text) when byte_size(text) <= @kept_bytes, do: text

  defp keep_end(text) do
    left_out = byte_size(text) - @kept_bytes
    kept = binary_part(text, left_out, @kept_bytes)
    "[#{left_out} bytes are left out here.]\n" <> kept
  end

  defp encode_result(%Result{} = result) do
    result
    |> Map.from_struct()
    |> JSON.encode!()
  end

  defp decode_result(json) do
    fields = JSON.decode!(json)

    %Result{
      status: fields["status"],
      output: fields["output"],
      outputs: fields["outputs"],
      summary: fields["summary"]
    }
  end

  defp machine_directory(machine, opts) do
    name = String.replace(machine, ~r/[^A-Za-z0-9_.-]/, "-")

    opts
    |> Keyword.fetch!(:root)
    |> Path.expand()
    |> Path.join(name)
  end

  defp digest(key) do
    :sha256
    |> :crypto.hash(key)
    |> Base.url_encode64(padding: false)
    |> binary_part(0, 16)
  end
end

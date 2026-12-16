defmodule WardrikComputer.Job do
  @moduledoc """
  A shell command that runs once in a computer, however many times it's asked for.

  The computer keeps the job's output and exit status under its `key`. Running a job whose `key` is
  already there waits for that command and returns its result, so a job outlives a dropped
  connection, a restart of Wardrik and the adapter's own limit on one command.

  `WardrikComputer` runs the model's commands this way, and an adapter runs a template's `setup`.
  """

  alias WardrikComputer.Adapter
  alias WardrikComputer.Command
  alias WardrikComputer.Output
  alias WardrikComputer.Unavailable

  @enforce_keys [:key, :script, :directory, :timeout]
  defstruct [:key, :script, :directory, :timeout, env: %{}]

  @type t() :: %__MODULE__{
          key: String.t(),
          script: String.t(),
          directory: String.t(),
          timeout: pos_integer(),
          env: %{String.t() => String.t()}
        }

  @typedoc """
  How a job ended, with the text it wrote: with an exit status, stopped at its `timeout`, or lost
  because the computer restarted while it ran.
  """
  @type outcome() ::
          {:finished, Output.t()}
          | {:expired, String.t()}
          | {:lost, String.t()}
          | {:error, String.t()}

  @wait_seconds 45
  @margin :timer.seconds(45)

  @attend Command.set_home() <>
            ~S"""
            jobs="$HOME/.wardrik/jobs"
            job="$jobs/$1"
            boot=$(cat /proc/sys/kernel/random/boot_id 2>/dev/null)
            failure=$(mkdir -p "$jobs" "$2" 2>&1 && cd "$2" 2>&1) || { echo failed; echo "$failure"; exit 0; }
            cd "$2"

            if mkdir "$job" 2>/dev/null; then
              printf %s "$boot" > "$job/boot"
              setsid sh -c '
                echo $$ > "$1/pid"
                if command -v bash >/dev/null 2>&1; then bash -c "$2"; else sh -c "$2"; fi
                echo $? > "$1/status.new"
                mv "$1/status.new" "$1/status"
              ' sh "$job" "$3" > "$job/output" 2>&1 < /dev/null &
            fi

            end=$(( $(date +%s) + $4 ))
            state=
            while [ ! -f "$job/status" ] && [ -z "$state" ]; do
              pid=$(cat "$job/pid" 2>/dev/null)
              if [ -n "$pid" ] && [ "$(cat "$job/boot")" != "$boot" ]; then state=lost
              elif [ -n "$pid" ] && ! kill -0 "$pid" 2>/dev/null; then state=lost
              elif [ "$(date +%s)" -ge "$end" ]; then state=running
              else sleep 0.2
              fi
            done

            if [ -f "$job/status" ]; then echo "finished $(cat "$job/status")"; else echo "$state"; fi
            size=$(wc -c < "$job/output")
            if [ "$size" -le 60000 ]; then cat "$job/output"
            else
              head -c 45000 "$job/output"
              printf '\n\n[%s bytes are left out here. The whole output is in %s.]\n\n' "$((size - 60000))" "$job/output"
              tail -c 15000 "$job/output"
            fi
            """

  @stop Command.set_home() <>
          ~S"""
          pid=$(cat "$HOME/.wardrik/jobs/$1/pid") || exit 0
          kill -s TERM -- "-$pid" 2>/dev/null
          sleep 1
          kill -s KILL -- "-$pid" 2>/dev/null
          exit 0
          """

  @doc """
  Runs the job in the computer `id`, or waits for it if it already runs there.

  A job still running after its `timeout` is stopped, with every process it started in its process
  group. Raises `WardrikComputer.Unavailable` if the computer stops while this waits: run the job
  again to learn how it ended.
  """
  @spec run(t(), String.t(), Adapter.entry()) :: outcome()
  def run(%__MODULE__{} = job, id, adapter) do
    deadline = System.monotonic_time(:millisecond) + job.timeout
    attend(job, id, adapter, deadline)
  end

  defp attend(job, id, {module, opts} = adapter, deadline) do
    left = deadline - System.monotonic_time(:millisecond)

    case module.run(id, build_command(job, left), opts) do
      {:ok, %Output{status: 0, text: text}} ->
        text
        |> String.split("\n", parts: 2)
        |> conclude(job, id, adapter, deadline)

      {:ok, %Output{}} ->
        raise Unavailable, "The computer stopped while a command ran in it."

      {:error, message} ->
        {:error, message}
    end
  end

  defp build_command(job, left) do
    seconds =
      left
      |> div(1000)
      |> max(0)
      |> min(@wait_seconds)

    %Command{
      argv: [
        "sh",
        "-c",
        @attend,
        "sh",
        job.key,
        job.directory,
        job.script,
        Integer.to_string(seconds)
      ],
      timeout: :timer.seconds(seconds) + @margin,
      env: job.env
    }
  end

  defp conclude(["finished " <> status, text], _job, _id, _adapter, _deadline),
    do: {:finished, %Output{status: String.to_integer(status), text: text}}

  defp conclude(["failed", text], job, _id, _adapter, _deadline),
    do: {:error, "The command couldn't start in #{job.directory}. #{text}"}

  defp conclude(["lost", text], _job, _id, _adapter, _deadline), do: {:lost, text}

  defp conclude(["running", text], job, id, adapter, deadline) do
    if System.monotonic_time(:millisecond) < deadline,
      do: attend(job, id, adapter, deadline),
      else: stop(job, id, adapter, text)
  end

  defp stop(job, id, {module, opts}, text) do
    command = %Command{argv: ["sh", "-c", @stop, "sh", job.key], timeout: @margin}

    with {:ok, _output} <- module.run(id, command, opts), do: {:expired, text}
  end
end

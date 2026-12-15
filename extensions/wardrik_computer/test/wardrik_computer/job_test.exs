defmodule WardrikComputer.JobTest do
  use ExUnit.Case, async: true

  alias WardrikComputer.Job
  alias WardrikComputer.Output
  alias WardrikComputer.Test.Local

  defmodule Stopped do
    def run(id, command, opts) do
      waiting = ~S(echo $$ > "$HOME/waiting"; exec "$@")
      argv = ["sh", "-c", waiting, "sh" | command.argv]
      Local.run(id, %{command | argv: argv}, opts)
    end
  end

  @moduletag :tmp_dir

  setup %{tmp_dir: root} do
    home = Path.join(root, "home/pc")
    File.mkdir_p!(home)
    %{adapter: {Local, root: root, test: self()}, directory: Path.join(root, "work")}
  end

  defp run(context, script, opts \\ []) do
    %Job{key: "k1", script: script, directory: context.directory, timeout: 20_000}
    |> struct!(opts)
    |> Job.run("pc", context.adapter)
  end

  defp job_path(context, name),
    do: Path.join([context.tmp_dir, "home/pc/.wardrik/jobs/k1", to_string(name)])

  defp put_job(context, files) do
    for {name, content} <- files do
      path = job_path(context, name)

      path
      |> Path.dirname()
      |> File.mkdir_p!()

      File.write!(path, content)
    end
  end

  defp read(context, name) do
    context.directory
    |> Path.join(name)
    |> File.read!()
  end

  test "returns the status and everything the command wrote", context do
    script = "pwd; echo \"it's\" >&2; exit 3"

    assert run(context, script) ==
             {:finished, %Output{status: 3, text: "#{context.directory}\nit's\n"}}
  end

  test "runs once, and returns the same result when it's asked for again", context do
    script = "echo ran >> log; wc -l < log"
    assert {:finished, %Output{status: 0, text: text}} = run(context, script)
    assert run(context, script) == {:finished, %Output{status: 0, text: text}}
    assert read(context, "log") == "ran\n"
  end

  test "waits for a command that already runs", context do
    fifo = Path.join(context.tmp_dir, "go")
    {_text, 0} = System.cmd("mkfifo", [fifo])
    script = "echo ran >> log; cat #{fifo}"

    first = Task.async(fn -> run(context, script) end)
    second = Task.async(fn -> run(context, script) end)
    {_text, 0} = System.cmd("sh", ["-c", "printf go > #{fifo}"])

    finished = {:finished, %Output{status: 0, text: "go"}}
    assert Task.await_many([first, second], 20_000) == [finished, finished]
    assert read(context, "log") == "ran\n"
  end

  test "stops a command at its timeout, with what it started", context do
    script = "echo begun; tail -f /dev/null & echo $! > child; wait"

    assert run(context, script, timeout: 1_000) == {:expired, "begun\n"}

    child =
      context
      |> read("child")
      |> String.trim()

    refute running?(child)
  end

  test "says a command was lost when its process is gone", context do
    assert run(context, "echo begun; kill -9 $PPID") == {:lost, "begun\n"}
  end

  test "says a command was lost when the computer restarted", context do
    put_job(context, boot: "another boot", pid: System.pid(), output: "begun\n")

    assert run(context, "echo again") == {:lost, "begun\n"}
  end

  test "leaves out the middle of a long output, and says where all of it is", context do
    script = "echo first; head -c 100000 /dev/zero | tr '\\0' x; echo; echo last"

    assert {:finished, %Output{status: 0, text: text}} =
             run(context, script)

    assert byte_size(text) < 61_000
    assert text =~ ~r/\Afirst\n.*\[40012 bytes are left out here\. .*last\n\z/s
    assert text =~ job_path(context, "output")
  end

  test "raises when the computer stops while it waits, and the next run finds the job", context do
    script = "echo begun; kill -9 $(cat ../home/pc/waiting); exit 4"
    waiting = {WardrikComputer.JobTest.Stopped, elem(context.adapter, 1)}

    assert_raise WardrikComputer.Unavailable, ~r/stopped while/, fn ->
      run(%{context | adapter: waiting}, script)
    end

    assert run(context, script) == {:finished, %Output{status: 4, text: "begun\n"}}
  end

  test "says when the directory can't be made", context do
    File.write!(context.directory, "a file")

    assert {:error, "The command couldn't start in " <> _rest} =
             run(context, "true")
  end

  defp running?(pid) do
    {state, _status} = System.cmd("ps", ["-o", "stat=", "-p", pid])
    state != "" and not String.starts_with?(state, "Z")
  end
end

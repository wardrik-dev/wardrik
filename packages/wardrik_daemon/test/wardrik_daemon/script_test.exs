defmodule WardrikDaemon.ScriptTest do
  use ExUnit.Case, async: true

  @moduletag :tmp_dir

  @node """
  #!/bin/sh
  running="$(dirname "$0")/running"
  echo "$1" >> "$(dirname "$0")/log"
  case "$1" in
    pid) cat "$running" 2> /dev/null || exit 1 ;;
    stop) (sleep 1; kill "$(cat "$running")"; rm "$running") > /dev/null 2>&1 & ;;
  esac
  """

  @systemctl """
  #!/bin/sh
  case "$2" in
    show) cat "$(dirname "$0")/service" 2> /dev/null || echo 0 ;;
    *) echo "systemctl $*" | tr ' ' '-' >> "$(dirname "$0")/log" ;;
  esac
  """

  setup %{tmp_dir: root} do
    bin = Path.join(root, "bin")
    File.mkdir_p!(bin)
    File.cp!("rel/overlays/bin/wardrik", Path.join(bin, "wardrik"))
    write_program(bin, "wardrikd", @node)
    write_program(bin, "systemctl", @systemctl)
    path = "#{bin}:#{System.get_env("PATH")}"

    %{
      bin: bin,
      env: [{"HOME", root}, {"PATH", path}, {"WARDRIK_NODE", nil}, {"WARDRIK_ENV_FILE", nil}]
    }
  end

  defp write_program(bin, name, text) do
    path = Path.join(bin, name)
    File.write!(path, text)
    File.chmod!(path, 0o755)
  end

  defp run(context, command) do
    context.bin
    |> Path.join("wardrik")
    |> System.cmd([command], env: context.env, stderr_to_stdout: true)
  end

  defp run_process(context) do
    port =
      Port.open({:spawn_executable, "/bin/sh"}, [:exit_status, args: ["-c", "exec sleep 60"]])

    {:os_pid, pid} = Port.info(port, :os_pid)

    context.bin
    |> Path.join("running")
    |> File.write!("#{pid}\n")

    {port, pid}
  end

  defp read_log(context) do
    context.bin
    |> Path.join("log")
    |> File.read!()
    |> String.split()
  end

  test "start starts the daemon", context do
    assert {"Wardrik is starting." <> _rest, 0} = run(context, "start")
    assert read_log(context) == ["pid", "daemon"]
  end

  test "start leaves a running daemon alone, and says so", context do
    {_port, pid} = run_process(context)
    assert run(context, "start") == {"Wardrik is already running (pid #{pid}).\n", 0}
    assert read_log(context) == ["pid"]
  end

  test "stop returns once the process has ended", context do
    {port, pid} = run_process(context)
    assert run(context, "stop") == {"Wardrik stopped.\n", 0}
    assert {_output, 1} = System.cmd("kill", ["-0", "#{pid}"], stderr_to_stdout: true)
    assert_receive {^port, {:exit_status, _status}}, 5_000
  end

  test "stop fails when nothing runs", context do
    assert run(context, "stop") ==
             {"wardrik: no daemon answers here, so there's nothing to stop\n", 1}

    assert read_log(context) == ["pid"]
  end

  test "restart starts a daemon that isn't running", context do
    assert {"Wardrik is starting." <> _rest, 0} = run(context, "restart")
    assert read_log(context) == ["pid", "daemon"]
  end

  test "restart starts the daemon once the old process has ended", context do
    {port, _pid} = run_process(context)
    assert {"Wardrik is starting." <> _rest, 0} = run(context, "restart")
    assert_receive {^port, {:exit_status, _status}}, 5_000
    assert read_log(context) == ["pid", "stop", "daemon"]
  end

  test "restart restarts the service when that runs the daemon", context do
    {_port, pid} = run_process(context)

    context.bin
    |> Path.join("service")
    |> File.write!("#{pid}\n")

    assert {output, 0} = run(context, "restart")
    assert output =~ "as the service wardrik"
    assert read_log(context) == ["pid", "systemctl---user-restart-wardrik"]
  end
end

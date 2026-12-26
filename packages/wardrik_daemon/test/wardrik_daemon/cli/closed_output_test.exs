defmodule WardrikDaemon.CLI.ClosedOutputTest do
  use ExUnit.Case, async: true

  alias WardrikDaemon.CLI

  test "returns 0 when standard output closes before the command finishes" do
    closed = spawn(fn -> :ok end)
    ref = Process.monitor(closed)
    assert_receive {:DOWN, ^ref, :process, ^closed, :normal}

    status =
      fn ->
        Process.group_leader(self(), closed)
        CLI.main(["help"], env: %{})
      end
      |> Task.async()
      |> Task.await()

    assert status == 0
  end
end

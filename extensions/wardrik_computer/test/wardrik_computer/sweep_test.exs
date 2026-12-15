defmodule WardrikComputer.SweepTest do
  use ExUnit.Case, async: true

  import ExUnit.CaptureLog

  alias WardrikComputer.Entry
  alias WardrikComputer.Test.Local

  defp start(context, list, opts \\ []) do
    name = Module.concat(__MODULE__, "T#{context.line}")
    adapter = {Local, root: "unused", test: self(), list: list}
    options = [name: name, adapter: adapter, templates: [app: [image: "node:24"]]]
    start_supervised!({WardrikComputer, Keyword.merge(options, opts)})
    name
  end

  defp entries do
    now = DateTime.utc_now()

    {:ok,
     [
       %Entry{id: "old", used_at: DateTime.add(now, -8, :day)},
       %Entry{id: "new", used_at: DateTime.add(now, -6, :day)}
     ]}
  end

  test "deletes the computers not used for a week, at start and when asked", context do
    name = start(context, &entries/0)
    assert_receive {:deleted, "old"}
    assert WardrikComputer.sweep(name) == {:ok, ["old"]}
    refute_received {:deleted, "new"}
  end

  test "sweeps again after the sweep time", context do
    start(context, &entries/0, sweep: 1)
    assert_receive {:deleted, "old"}
    assert_receive {:deleted, "old"}
  end

  test "deletes nothing when unused is infinity", context do
    name = start(context, &entries/0, unused: :infinity)
    assert WardrikComputer.sweep(name) == {:ok, []}
    refute_received {:deleted, _id}
  end

  test "a failed sweep is logged, and leaves the rest running", context do
    test = self()

    fail = fn ->
      send(test, {:listing, self()})
      {:error, "no such token"}
    end

    log =
      capture_log(fn ->
        name = start(context, fail)
        assert_receive {:listing, sweeper}
        monitor = Process.monitor(sweeper)
        assert_receive {:DOWN, ^monitor, :process, ^sweeper, _reason}
        assert WardrikComputer.sweep(name) == {:error, "no such token"}
      end)

    assert log =~ "Unused computers couldn't be deleted: no such token"
  end
end

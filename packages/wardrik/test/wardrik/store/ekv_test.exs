defmodule Wardrik.Store.EKVTest do
  use ExUnit.Case, async: true
  use Wardrik.Store.Conformance
  use Wardrik.Store.DurablePagesConformance

  alias Wardrik.Store.EKV.Checkpointer

  setup_all do
    dir =
      Path.join(
        System.tmp_dir!(),
        "wardrik_store_ekv_#{System.pid()}_#{System.unique_integer([:positive])}"
      )

    on_exit(fn -> File.rm_rf!(dir) end)

    store = Wardrik.Store.EKV.new(name: :wardrik_store_test, data_dir: dir, log: false)
    start_supervised!({Wardrik.Store, store})
    %{store: store}
  end

  test "keeps its keys apart from others in the same instance", %{store: store} do
    :ok = EKV.put(:wardrik_store_test, "agents/digest", :agent)

    assert Wardrik.Store.keys(store) == Wardrik.Store.keys(store, "")
    refute "agents/digest" in Wardrik.Store.keys(store)
  end

  test "keeps a shard's log from growing while writes go on" do
    dir = Path.join(System.tmp_dir!(), "wardrik_ekv_log_#{System.unique_integer([:positive])}")
    on_exit(fn -> File.rm_rf!(dir) end)
    limit = 1_000_000

    store =
      Wardrik.Store.EKV.new(
        name: :wardrik_store_log_test,
        data_dir: dir,
        shards: 1,
        wal_size_limit: limit,
        log: false
      )

    start_supervised!(Supervisor.child_spec({Wardrik.Store, store}, id: :log_test))
    text = String.duplicate("x", 50_000)
    writers = for n <- 1..4, do: Task.async(fn -> write_until_written(store, text, n, 1) end)
    Task.await_many(writers, 60_000)

    log = Path.join(dir, "shard_0.db-wal")
    checkpointer = %Checkpointer{data_dir: dir, limit: limit}
    assert :ok = Checkpointer.restart_logs(checkpointer)
    {:ok, _vsn} = Wardrik.Store.put(store, "last", 1, if_vsn: nil)
    assert File.stat!(log).size <= limit + 200_000
    assert Wardrik.Store.get(store, "1/100") == text
  end

  test "keeps running when its checkpointers' supervisor gives up" do
    disk = Module.concat(:wardrik_store_test, Disk)
    ekv = find_child(disk, EKV)
    checkpointers = find_child(disk, Checkpointer)
    ref = Process.monitor(checkpointers)
    Process.exit(checkpointers, :kill)
    assert_receive {:DOWN, ^ref, :process, ^checkpointers, :killed}

    restarted = find_restarted(disk, checkpointers)
    assert find_child(disk, EKV) == ekv
    assert is_pid(find_child(restarted, Checkpointer))
  end

  defp find_restarted(supervisor, stopped) do
    case find_child(supervisor, Checkpointer) do
      pid when is_pid(pid) and pid != stopped -> pid
      _stopped -> find_restarted(supervisor, stopped)
    end
  end

  defp find_child(supervisor, id) do
    supervisor
    |> Supervisor.which_children()
    |> Enum.find_value(fn {child, pid, _type, _modules} -> child_matches?(child, id) && pid end)
  end

  defp child_matches?(id, id), do: true
  defp child_matches?({id, _name}, id), do: true
  defp child_matches?(_child, _id), do: false

  defp write_until_written(_store, _text, _writer, 101), do: :ok

  defp write_until_written(store, text, writer, n) do
    {:ok, _vsn} = Wardrik.Store.put(store, "#{writer}/#{n}", text, if_vsn: nil)
    write_until_written(store, text, writer, n + 1)
  end
end

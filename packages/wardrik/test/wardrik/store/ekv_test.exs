defmodule Wardrik.Store.EKVTest do
  use ExUnit.Case, async: true
  use Wardrik.Store.Conformance
  use Wardrik.Store.DurablePagesConformance

  alias Wardrik.Store.EKV.Checkpointer
  alias Wardrik.Store.EKV.Vacuum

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

  test "starts a log again when another checkpoint of the shard is running" do
    dir = Path.join(System.tmp_dir!(), "wardrik_ekv_busy_#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)
    on_exit(fn -> File.rm_rf!(dir) end)
    path = Path.join(dir, "shard_0.db")
    {:ok, writer} = EKV.Sqlite3.open(path)
    write_log(writer, 40)
    test = self()
    reader = Task.async(fn -> read_until_stopped(path, test) end)
    assert_receive :reading, 1_000
    write_log(writer, 40)
    other = Task.async(fn -> restart_slowly(path) end)
    wait_for_checkpoint(writer)
    Process.send_after(reader.pid, :stop, 300)

    assert :ok = Checkpointer.restart_logs(%Checkpointer{data_dir: dir, limit: 1_000_000})
    :ok = EKV.Sqlite3.execute(writer, "PRAGMA busy_timeout=0")
    assert :ok = EKV.Sqlite3.execute(writer, "INSERT INTO kept (text) VALUES ('last')")
    assert File.stat!(path <> "-wal").size < 1_000_000
    Task.await_many([reader, other])
  end

  test "keeps running when its checkpointers' supervisor gives up" do
    disk = Module.concat(:wardrik_store_test, Disk)
    ekv = find_child(disk, EKV)
    checkpointers = find_child(disk, Checkpointer)
    ref = Process.monitor(checkpointers)
    Process.exit(checkpointers, :kill)
    assert_receive {:DOWN, ^ref, :process, ^checkpointers, :killed}

    restarted = find_restarted(disk, Checkpointer, checkpointers)
    assert find_child(disk, EKV) == ekv
    assert is_pid(find_child(restarted, Checkpointer))
  end

  test "gives the disk back the space of deleted data while writes go on" do
    dir = Path.join(System.tmp_dir!(), "wardrik_ekv_vacuum_#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)
    on_exit(fn -> File.rm_rf!(dir) end)
    path = Path.join(dir, "shard_0.db")
    {:ok, writer} = EKV.Sqlite3.open(path)
    :ok = EKV.Sqlite3.execute(writer, "PRAGMA auto_vacuum=INCREMENTAL")
    write_log(writer, 400)
    :ok = EKV.Sqlite3.execute(writer, "DELETE FROM kept WHERE rowid % 40 != 0")
    {:ok, _copied} = EKV.Sqlite3.fetch_all(writer, "PRAGMA wal_checkpoint(TRUNCATE)", [])
    before = File.stat!(path).size

    assert :ok = Vacuum.shrink_files(%Vacuum{data_dir: dir, limit: 100_000_000})
    assert File.stat!(path).size == before

    shrink = Task.async(fn -> Vacuum.shrink_files(%Vacuum{data_dir: dir, limit: 1_000_000}) end)
    for _n <- 1..20, do: :ok = EKV.Sqlite3.execute(writer, "INSERT INTO kept VALUES ('new')")
    assert :ok = Task.await(shrink, 30_000)

    {:ok, _copied} = EKV.Sqlite3.fetch_all(writer, "PRAGMA wal_checkpoint(TRUNCATE)", [])
    assert File.stat!(path).size < div(before, 10)
    assert {:ok, [[30]]} = EKV.Sqlite3.fetch_all(writer, "SELECT count(*) FROM kept", [])
    assert {:ok, [["ok"]]} = EKV.Sqlite3.fetch_all(writer, "PRAGMA integrity_check", [])
  end

  test "leaves a database without incremental vacuum as it is" do
    dir = Path.join(System.tmp_dir!(), "wardrik_ekv_full_#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)
    on_exit(fn -> File.rm_rf!(dir) end)
    path = Path.join(dir, "shard_0.db")
    {:ok, writer} = EKV.Sqlite3.open(path)
    write_log(writer, 40)
    :ok = EKV.Sqlite3.execute(writer, "DELETE FROM kept")
    {:ok, _copied} = EKV.Sqlite3.fetch_all(writer, "PRAGMA wal_checkpoint(TRUNCATE)", [])
    before = File.stat!(path).size

    assert :ok = Vacuum.shrink_files(%Vacuum{data_dir: dir, limit: 100_000})
    assert File.stat!(path).size == before
  end

  test "keeps the store running when its vacuum crashes once, and then four times" do
    disk = Module.concat(:wardrik_store_test, Disk)
    ekv = find_child(disk, EKV)
    vacuums = find_child(disk, Vacuum)
    kill_child(vacuums)
    assert find_child(disk, Vacuum) == vacuums

    ref = Process.monitor(vacuums)
    for _crash <- 1..3, do: kill_child(vacuums)
    assert_receive {:DOWN, ^ref, :process, ^vacuums, :shutdown}
    assert is_pid(find_restarted(disk, Vacuum, vacuums))
    assert find_child(disk, EKV) == ekv
  end

  defp kill_child(supervisor) do
    pid = find_child(supervisor, Vacuum)
    ref = Process.monitor(pid)
    Process.exit(pid, :kill)
    assert_receive {:DOWN, ^ref, :process, ^pid, :killed}
  end

  defp find_restarted(supervisor, id, stopped) do
    case find_child(supervisor, id) do
      pid when is_pid(pid) and pid != stopped -> pid
      _stopped -> find_restarted(supervisor, id, stopped)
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

  defp write_log(db, count) do
    text = String.duplicate("x", 50_000)
    row = "INSERT INTO kept (text) VALUES ('#{text}')"

    settings = [
      "PRAGMA journal_mode=WAL",
      "PRAGMA wal_autocheckpoint=0",
      "PRAGMA journal_size_limit=500000",
      "CREATE TABLE IF NOT EXISTS kept (text TEXT)"
    ]

    rows = List.duplicate(row, count)
    for statement <- settings ++ rows, do: :ok = EKV.Sqlite3.execute(db, statement)
  end

  defp read_until_stopped(path, test) do
    {:ok, db} = EKV.Sqlite3.open(path)
    :ok = EKV.Sqlite3.execute(db, "BEGIN")
    {:ok, [[_count]]} = EKV.Sqlite3.fetch_all(db, "SELECT count(*) FROM kept", [])
    send(test, :reading)
    assert_receive :stop, 10_000
    EKV.Sqlite3.execute(db, "COMMIT")
  end

  defp restart_slowly(path) do
    {:ok, db} = EKV.Sqlite3.open(path)
    :ok = EKV.Sqlite3.execute(db, "PRAGMA busy_timeout=5000")
    restart_when_free(db)
  end

  defp restart_when_free(db) do
    case EKV.Sqlite3.fetch_all(db, "PRAGMA wal_checkpoint(RESTART)", []) do
      {:ok, [[1, -1, -1]]} -> restart_when_free(db)
      result -> result
    end
  end

  defp wait_for_checkpoint(db) do
    case EKV.Sqlite3.fetch_all(db, "PRAGMA wal_checkpoint(PASSIVE)", []) do
      {:ok, [[1, -1, -1]]} -> :ok
      _not_running -> wait_for_checkpoint(db)
    end
  end

  defp write_until_written(_store, _text, _writer, 101), do: :ok

  defp write_until_written(store, text, writer, n) do
    {:ok, _vsn} = Wardrik.Store.put(store, "#{writer}/#{n}", text, if_vsn: nil)
    write_until_written(store, text, writer, n + 1)
  end
end

defmodule Wardrik.Store.EKVShardsTest do
  use ExUnit.Case, async: false

  alias Wardrik.Store.EKV, as: DiskStore
  alias Wardrik.Store.EKV.Shards
  alias Wardrik.Test.Peer

  @moduletag :capture_log
  @name :wardrik_shards_test

  setup do
    root = Path.join(System.tmp_dir!(), "wardrik_shards_#{System.unique_integer([:positive])}")
    on_exit(fn -> File.rm_rf!(root) end)
    %{root: root}
  end

  test "a new store on one node has 8 shards, which the previous release can open", %{root: root} do
    options = build_options(root, "one", cluster_size: 1)
    assert start_and_count(options) == 8
    assert Shards.fetch_count(options) == {:ok, 8}
  end

  test "a store keeps the count that its files were made with", %{root: root} do
    options = build_options(root, "old", cluster_size: 1)
    assert start_and_count([shards: 4] ++ options) == 4
    assert start_and_count(options) == 4
  end

  test "a new node of a cluster that can't wait has 8 shards", %{root: root} do
    options = build_options(root, "unasked", cluster_size: 3)
    start_supervised!({Shards, options})
    assert Shards.fetch_count(options) == {:ok, 8}
  end

  test "a new node without a majority doesn't choose a count", %{root: root} do
    options = build_options(root, "alone", cluster_size: 3, wait_for_quorum: 300)
    start_supervised!({Shards, options})
    assert Shards.fetch_count(options) == {:error, :no_quorum}
  end

  test "a new node uses the count of a node that runs the store", %{root: root} do
    other = Peer.start()
    start_on(other, build_options(root, "running", cluster_size: 3, shards: 4))

    options = build_options(root, "joining", cluster_size: 3, wait_for_quorum: 10_000)
    start_supervised!({Shards, options})
    assert Shards.fetch_count(options) == {:ok, 4}
  end

  test "new nodes that start together choose the same count", %{root: root} do
    other = Peer.start()
    options = build_options(root, "together", cluster_size: 2, wait_for_quorum: 10_000)
    there = build_options(root, "there", cluster_size: 2, wait_for_quorum: 10_000)

    asked = Task.async(fn -> start_on(other, there) end)
    start_supervised!({Wardrik.Store, DiskStore.new(options)})
    Task.await(asked, 20_000)

    assert %{shards: 8} = EKV.info(@name)
    assert %{shards: 8} = :erpc.call(other, EKV, :info, [@name])
  end

  test "the store keeps running when the process that answers for it crashes", %{root: root} do
    options = build_options(root, "crash", cluster_size: 1)
    start_supervised!({Wardrik.Store, DiskStore.new(options)})
    supervisor = :"#{@name}_ekv_sup"
    ekv = Process.whereis(supervisor)

    shards =
      @name
      |> Module.concat("Shards")
      |> Process.whereis()

    ref = Process.monitor(shards)
    Process.exit(shards, :kill)
    assert_receive {:DOWN, ^ref, :process, ^shards, :killed}

    assert Process.whereis(supervisor) == ekv
    assert %{shards: 8} = EKV.info(@name)
  end

  defp start_and_count(options) do
    start_supervised!({Wardrik.Store, DiskStore.new(options)})
    %{shards: count} = EKV.info(@name)
    :ok = stop_supervised(Wardrik.Store)
    count
  end

  defp start_on(node, options) do
    spec =
      options
      |> DiskStore.new()
      |> Wardrik.Store.child_spec()

    {:ok, _pid} = :erpc.call(node, :supervisor, :start_child, [:kernel_safe_sup, spec])
  end

  defp build_options(root, dir, opts),
    do: [name: @name, data_dir: Path.join(root, dir), log: false] ++ opts
end

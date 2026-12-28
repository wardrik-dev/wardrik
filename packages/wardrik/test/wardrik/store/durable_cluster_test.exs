defmodule Wardrik.Store.DurableClusterTest do
  use ExUnit.Case, async: false

  alias Wardrik.Store.Durable

  @moduletag :capture_log
  @name :wardrik_durable_cluster_test

  setup_all do
    root =
      Path.join(
        System.tmp_dir!(),
        "wardrik_durable_cluster_#{System.pid()}_#{System.unique_integer([:positive])}"
      )

    on_exit(fn -> File.rm_rf!(root) end)

    saver = Wardrik.Test.Peer.start()
    other = Wardrik.Test.Peer.start()

    here = start_store(Path.join(root, "here"), [])
    start_supervised!({Wardrik.Store, here})

    for {node, dir} <- [{saver, "saver"}, {other, "other"}] do
      store = start_store(Path.join(root, dir), replication_batch_flush_ms: 2_000)
      spec = Wardrik.Store.child_spec(store)
      {:ok, _pid} = :erpc.call(node, :supervisor, :start_child, [:kernel_safe_sup, spec])
    end

    :ok = EKV.await_quorum(@name, 10_000)
    {:ok, backend} = Durable.init_backend(store: here)
    %{backend: backend.state, saver: saver}
  end

  test "a node reads a state with all its pages as soon as another node saves it",
       %{backend: backend, saver: saver} do
    conversation = Enum.map(1..40, &%{"text" => "step #{&1}"})
    data = %{"conversation" => conversation}

    missing =
      for number <- 1..20,
          key = "agents/long_#{number}",
          :ok = save_twice(saver, backend, key, data),
          not match?(
            {:ok, %{body: ^data}},
            Durable.get_object(backend, key, consistent: true)
          ),
          do: key

    assert missing == []
  end

  test "a node reads the version of a state that another node saved last",
       %{backend: backend, saver: saver} do
    stale =
      for number <- 1..20,
          key = "agents/short_#{number}",
          :ok = save_twice(saver, backend, key, %{"step" => 2}),
          {:ok, %{body: body}} = Durable.get_object(backend, key, consistent: true),
          body != %{"step" => 2},
          do: key

    assert stale == []
  end

  test "a node claims a state that a consistent read found missing",
       %{backend: backend, saver: saver} do
    assert {:error, :not_found} = Durable.get_object(backend, "agents/new", consistent: true)

    assert {:ok, {:claimed, _etag}} =
             :erpc.call(saver, Durable, :try_claim, [backend, "agents/new", %{"step" => 1}])
  end

  defp save_twice(saver, backend, key, data) do
    {:ok, {:claimed, etag}} =
      :erpc.call(saver, Durable, :try_claim, [backend, key, %{"step" => 1}])

    {:ok, _second} =
      :erpc.call(saver, Durable, :put_object, [backend, key, data, [etag: etag]])

    :ok
  end

  defp start_store(dir, opts) do
    [name: @name, data_dir: dir, cluster_size: 3, log: false, wait_for_quorum: false]
    |> Keyword.merge(opts)
    |> Wardrik.Store.EKV.new()
  end
end

defmodule Wardrik.Test.Peer do
  @moduledoc """
  Starts a second node for a test, linked to the calling process, with the test's code on it.
  """

  import ExUnit.Assertions

  @doc "Starts this node's distribution if it isn't on, then a peer node, and returns the peer."
  @spec start() :: node()
  def start do
    :ok = start_distribution()
    atom = Node.get_cookie()
    cookie = Atom.to_charlist(atom)
    number = System.unique_integer([:positive])
    name = :"wardrik_peer_#{number}"

    {:ok, _peer, other} =
      :peer.start_link(%{
        name: name,
        host: ~c"127.0.0.1",
        longnames: true,
        args: [~c"-setcookie", cookie]
      })

    paths = :code.get_path()
    :ok = :erpc.call(other, :code, :add_paths, [paths])
    {:ok, _apps} = :erpc.call(other, :application, :ensure_all_started, [:elixir])
    other
  end

  @doc """
  Starts a `Group` with `opts` on `other`, and returns once the group of the same name on this
  node, which must be running, lists a member from `other`.
  """
  @spec start_group(node(), keyword()) :: :ok
  def start_group(other, opts) do
    group = Keyword.fetch!(opts, :name)
    spec = Group.child_spec(opts)
    {:ok, _pid} = :erpc.call(other, :supervisor, :start_child, [:kernel_safe_sup, spec])
    :ok = Group.monitor(group, "peer-ready")
    :ok = :erpc.call(other, Group, :join, [group, "peer-ready"])
    assert_receive {:group, [%Group.Event{type: :joined, key: "peer-ready"} | _rest], _info}
    :ok = Group.demonitor(group, "peer-ready")
  end

  defp start_distribution do
    {_output, 0} = System.cmd("epmd", ["-daemon"])
    number = System.unique_integer([:positive])
    name = :"wardrik_test_#{number}@127.0.0.1"

    case :net_kernel.start(name, %{name_domain: :longnames}) do
      {:ok, _pid} -> :ok
      {:error, {:already_started, _pid}} -> :ok
    end
  end
end

defmodule Wardrik.Workflows.ServersTest do
  use ExUnit.Case, async: false
  use Mimic

  import ExUnit.CaptureLog
  import Wardrik.Test.Wardrik

  alias Wardrik.Workflows.Engine
  alias Wardrik.Workflows.Run

  @moduletag :tmp_dir

  setup :set_mimic_global

  setup %{tmp_dir: root} = context do
    {_fake, endpoints} = Wardrik.Test.Model.start()
    store_name = :"store #{context.test}"
    store = Wardrik.Test.Store.new(store_name)

    wardrik =
      Wardrik.new(
        endpoints: endpoints,
        authorizer: {Wardrik.Test.Allow, []},
        resolver: {Wardrik.Test.Owned, :"wardrik #{context.test}"},
        name: :"wardrik #{context.test}",
        store: store,
        runners: [box: {Wardrik.Runner.Local, root: Path.join(root, "machines")}]
      )

    start_supervised!({Wardrik.Store, store})
    start_supervised!({Wardrik, wardrik})
    %{wardrik: wardrik, scope: owner(wardrik), root: root}
  end

  test "carries on a run while the registry still names its stopped server", context do
    go = Path.join(context.root, "go")

    fields = %{
      "name" => "quick",
      "env" => %{"GO" => go},
      "jobs" => %{
        "wait" => %{
          "runs-on" => "box",
          "steps" => [%{"run" => "while [ ! -f \"$GO\" ]; do sleep 0.05; done"}]
        }
      }
    }

    {:ok, %Run{id: id}} = Engine.start(context.scope, fields)
    :ok = Engine.subscribe(context.wardrik, id)

    :ok =
      context.wardrik
      |> Engine.servers()
      |> DurableServer.Supervisor.terminate_child(id)

    taken = :counters.new(1, [])

    stub(DurableServer.Supervisor, :__register_child__, fn supervisor, key, meta ->
      register_once_taken(taken, id, [supervisor, key, meta])
    end)

    log = capture_log(fn -> assert Engine.carry_on(context.wardrik, id) == :ok end)
    File.touch!(go)

    assert_receive {Engine, %Run{id: ^id, status: :success}}, 10_000
    assert :counters.get(taken, 1) == 1
    assert log =~ id
  end

  defp register_once_taken(taken, id, [_supervisor, id, _meta] = args) do
    case :counters.get(taken, 1) do
      0 ->
        :counters.add(taken, 1, 1)
        {:error, :taken}

      _later ->
        Mimic.call_original(DurableServer.Supervisor, :__register_child__, args)
    end
  end

  defp register_once_taken(_taken, _id, args),
    do: Mimic.call_original(DurableServer.Supervisor, :__register_child__, args)
end

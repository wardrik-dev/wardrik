defmodule Wardrik.Chat.RepliesTest do
  use ExUnit.Case, async: false
  use Mimic

  import ExUnit.CaptureLog
  import Wardrik.Chat.Test

  alias Wardrik.Chat.Inbound
  alias Wardrik.Chat.Member
  alias Wardrik.Chat.Outbound

  setup :set_mimic_global
  setup :start_channel

  test "answers a message that comes while the room's last process is still letting go of it",
       context do
    Wardrik.Chat.Rooms.join(context.workspace, "C1")
    taken = :counters.new(1, [])

    stub(DurableServer.Supervisor, :__register_child__, fn supervisor, key, meta ->
      register_once_taken(taken, [supervisor, key, meta])
    end)

    inbound = %Inbound{
      room: "C1",
      id: "1.1",
      sender: %Member{id: "U3", name: "ana"},
      text: "Hi",
      mentioned?: true
    }

    log =
      capture_log(fn ->
        assert {:asked, _conversation} = Wardrik.Chat.answer_inbound(context.workspace, inbound)
      end)

    assert_receive {:delivered, %Outbound{body: {:reply, "Answered: Hi", _answering}}}
    assert :counters.get(taken, 1) == 1
    assert log =~ "T1/C1"
  end

  defp register_once_taken(taken, [_supervisor, "T1/C1", _meta] = args) do
    case :counters.get(taken, 1) do
      0 ->
        :counters.add(taken, 1, 1)
        {:error, :taken}

      _later ->
        Mimic.call_original(DurableServer.Supervisor, :__register_child__, args)
    end
  end

  defp register_once_taken(_taken, args),
    do: Mimic.call_original(DurableServer.Supervisor, :__register_child__, args)
end

defmodule WardrikTelegram.PollerTest do
  use ExUnit.Case, async: false
  use Mimic

  import ExUnit.CaptureLog
  import WardrikTelegram.Test.Telegram

  alias WardrikTelegram.Poller

  setup :set_mimic_global

  defp find_poller(context) do
    :global.whereis_name({Poller, context.wardrik, "telegram"})
  end

  defp kill(pid) do
    ref = Process.monitor(pid)
    Process.exit(pid, :kill)
    assert_receive {:DOWN, ^ref, :process, ^pid, _killed}
  end

  test "lists the bot's commands, then asks from the last update on", context do
    context = Map.merge(context, start_wardrik(context))
    assert_receive {:telegram, "setMyCommands", %{"commands" => commands}}, 2_000
    assert Enum.map(commands, & &1["command"]) == ["help", "stop"]

    push(context, "message", private("/help", 1))
    assert_receive {:telegram, "sendMessage", %{"text" => "👋 Hi!" <> _}}, 2_000
    assert_receive {:polled, 0}
    assert_receive {:polled, offset} when offset > 0, 2_000
    refute_receive {:telegram, "sendMessage", _again}, 200
  end

  @tag polls: [{:fail, 409, "Conflict: can't use getUpdates method while webhook is active"}]
  test "says why Telegram sent nothing, and asks again", context do
    log =
      capture_log(fn ->
        context = Map.merge(context, start_wardrik(context))
        push(context, "message", private("/help", 1))
        assert_receive {:telegram, "sendMessage", %{"text" => "👋 Hi!" <> _}}, 3_000
      end)

    assert log =~ "Telegram sent the bot no updates: Conflict"
  end

  test "stops asking when Telegram refuses the token", context do
    log =
      capture_log(fn ->
        context
        |> Map.put(:telegram, token: "refused")
        |> start_wardrik()

        assert_receive {:telegram, "getMe", _params}, 2_000
        refute_receive {:polled, _offset}, 100
      end)

    assert log =~ "Telegram refused the bot's token, so the bot is off."
    refute log =~ "botrefused"
  end

  test "comes back when killed, four times too, and leaves the agents running", context do
    context = Map.merge(context, start_wardrik(context))
    define(context.owner, "acme/triage")
    wardrik = Wardrik.Instance.fetch!(context.wardrik)
    {:ok, agent} = Wardrik.Operations.Running.ensure_awake(wardrik, "acme/triage")
    assert_receive {:telegram, "setMyCommands", _commands}, 2_000

    for _time <- 1..4 do
      context
      |> find_poller()
      |> kill()

      assert_receive {:telegram, "setMyCommands", _commands}, 5_000
    end

    push(context, "message", private("/help", 1))
    assert_receive {:telegram, "sendMessage", %{"text" => "👋 Hi!" <> _}}, 5_000
    assert Process.alive?(agent)
  end

  test "waits while another asks, and takes over when it stops", context do
    context = Map.merge(context, start_wardrik(context))
    assert_receive {:telegram, "getMe", _params}, 2_000
    assert_receive {:telegram, "setMyCommands", _commands}, 2_000
    standby = start_supervised!({Poller, context.channel})
    refute_receive {:telegram, "getMe", _params}, 200

    holder = find_poller(context)
    refute holder == standby
    :sys.suspend(holder)
    kill(holder)
    assert_receive {:telegram, "getMe", _params}, 5_000
    assert is_pid(find_poller(context))
  end
end

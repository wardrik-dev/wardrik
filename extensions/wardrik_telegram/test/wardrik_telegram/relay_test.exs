defmodule WardrikTelegram.RelayTest do
  use ExUnit.Case, async: false
  use Mimic

  import WardrikTelegram.Test.Telegram

  @secret "relay-secret"

  setup :set_mimic_global

  setup context do
    context
    |> Map.put(:telegram, signing_secret: @secret, api_url: "https://relay.example")
    |> start_wardrik()
  end

  defp sign(body, opts \\ []) do
    time = Keyword.get(opts, :time, System.system_time(:second))

    signature =
      :hmac
      |> :crypto.mac(:sha256, @secret, "msg_1.#{time}.#{body}")
      |> Base.encode64()

    %{
      "webhook-id" => "msg_1",
      "webhook-timestamp" => to_string(time),
      "webhook-signature" => "v1," <> signature
    }
  end

  defp relay(context, body, headers) do
    {:ok, {WardrikTelegram, options}} =
      Wardrik.Operations.Channels.fetch(context.wardrik, "telegram")

    WardrikTelegram.request(%{path: "events", body: body, headers: headers}, options)
  end

  defp build_help, do: JSON.encode!(%{update_id: 1, message: private("/help", 1)})

  test "takes a signed update, and calls Telegram's API at the relay's address", context do
    body = build_help()
    assert %{status: 202} = relay(context, body, sign(body))
    assert_receive {:telegram, "sendMessage", %{"text" => "👋 Hi!" <> _}}, 2_000
    assert_receive {:telegram_host, "relay.example"}
    refute_received {:polled, _offset}
  end

  test "refuses what isn't signed, is too old, or isn't an update", context do
    body = build_help()
    old = System.system_time(:second) - 301
    assert %{status: 401} = relay(context, body, %{})
    assert %{status: 401} = relay(context, body, sign(body, time: old))
    assert %{status: 400} = relay(context, "[]", sign("[]"))
    refute_receive {:telegram, "sendMessage", _hello}, 100
  end

  test "comes back when killed, and takes updates again", context do
    assert_receive {:telegram, "getMe", _params}, 2_000

    [context.wardrik, "Channels", "telegram", "Relay"]
    |> Module.concat()
    |> Process.whereis()
    |> Process.exit(:kill)

    assert_receive {:telegram, "getMe", _params}, 2_000
    body = build_help()
    assert %{status: 202} = relay(context, body, sign(body))
    assert_receive {:telegram, "sendMessage", %{"text" => "👋 Hi!" <> _}}, 2_000
  end
end

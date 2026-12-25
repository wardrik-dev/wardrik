defmodule WardrikDiscord.RelayTest do
  use ExUnit.Case, async: false
  use Mimic

  import WardrikDiscord.Test.Discord

  @secret "relay-secret"

  setup :set_mimic_global

  setup context do
    context
    |> Map.put(:discord, signing_secret: @secret, api_url: "https://relay.example/discord/v10")
    |> start_wardrik()
  end

  defp sign(body, opts \\ []) do
    id = "msg_1"
    time = Keyword.get(opts, :time, System.system_time(:second))

    signature =
      :hmac
      |> :crypto.mac(:sha256, @secret, "#{id}.#{time}.#{body}")
      |> Base.encode64()

    %{
      "webhook-id" => id,
      "webhook-timestamp" => to_string(time),
      "webhook-signature" => "v1," <> signature
    }
  end

  defp relay(context, type, data, opts \\ []) do
    body = JSON.encode!(%{t: type, d: data})
    headers = Keyword.get_lazy(opts, :headers, fn -> sign(body, opts) end)
    WardrikDiscord.Relay.request(context.channel, %{path: "events", body: body, headers: headers})
  end

  test "takes a signed event, and answers the message it carries", context do
    define(context.owner, "acme/triage", channels: ["discord"])
    answers([answer("Hello.")])

    assert %{status: 202} = relay(context, "MESSAGE_CREATE", message("<@999> hi", "100"))
    assert_receive {:discord, "POST", "/channels/C1/messages", %{"content" => "👋" <> _}}, 2_000
  end

  test "calls Discord's API at the relay's address", context do
    relay(context, "GUILD_CREATE", %{id: "G1", channels: []})

    path = "/applications/999/guilds/G1/commands"
    assert_receive {:discord, "PUT", ^path, commands}, 2_000
    assert_receive {:discord_host, "relay.example", ^path}
    assert Enum.any?(commands, &(&1["name"] == "help"))
  end

  test "registers its commands once in each server it hears from", context do
    define(context.owner, "acme/triage", channels: ["discord"])
    answers([answer("Hello."), answer("Again.")])
    path = "/applications/999/guilds/G1/commands"

    relay(context, "MESSAGE_CREATE", message("<@999> hi", "100"))
    assert_receive {:discord, "PUT", ^path, _commands}, 2_000

    relay(context, "MESSAGE_CREATE", message("<@999> again", "102"))
    assert_receive {:discord, "POST", "/channels/C1/messages", _message}, 2_000
    refute_receive {:discord, "PUT", ^path, _commands}, 200
  end

  test "refuses an event that isn't signed", context do
    assert %{status: 401} = relay(context, "MESSAGE_CREATE", %{}, headers: %{})
  end

  test "refuses an event signed over five minutes ago", context do
    time = System.system_time(:second) - 301
    assert %{status: 401} = relay(context, "MESSAGE_CREATE", %{}, time: time)
  end

  test "refuses a body that isn't an event", context do
    body = "[]"
    request = %{path: "events", body: body, headers: sign(body)}
    assert %{status: 400} = WardrikDiscord.Relay.request(context.channel, request)
  end

  test "comes back when killed, and takes events again", context do
    define(context.owner, "acme/triage", channels: ["discord"])
    answers([answer("Hello.")])
    assert_receive {:discord, "GET", "/users/@me", nil}, 2_000

    [context.wardrik, "Channels", "discord", "Relay"]
    |> Module.concat()
    |> Process.whereis()
    |> Process.exit(:kill)

    assert_receive {:discord, "GET", "/users/@me", nil}, 2_000
    assert %{status: 202} = relay(context, "MESSAGE_CREATE", message("<@999> hi", "101"))
    assert_receive {:discord, "POST", "/channels/C1/messages", _message}, 2_000
  end
end

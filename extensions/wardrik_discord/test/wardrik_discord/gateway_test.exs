defmodule WardrikDiscord.GatewayTest do
  use ExUnit.Case, async: false
  use Mimic

  import WardrikDiscord.Test.Discord
  import WardrikDiscord.Test.Gateway

  setup :set_mimic_global
  setup :start_gateway
  setup :start_wardrik

  defp identify do
    assert_receive {:gateway, socket, %{"op" => 2, "d" => identified}}, 2_000
    assert %{"token" => "discord-test", "intents" => 37_377} = identified
    socket
  end

  defp ready(socket, context) do
    send(
      socket,
      {:push,
       %{
         op: 0,
         t: "READY",
         s: 1,
         d: %{session_id: "s1", resume_gateway_url: context.gateway_url, user: %{id: "999"}}
       }}
    )
  end

  test "identifies, and passes on the messages it takes", context do
    define(context.owner, "acme/triage", channels: ["discord"])
    answers([answer("Hello.")])
    socket = identify()
    ready(socket, context)

    message = message("<@999> hi", "100")
    send(socket, {:push, %{op: 0, t: "MESSAGE_CREATE", s: 2, d: message}})

    assert_receive {:discord, "POST", "/channels/C1/messages", %{"content" => "👋" <> _}}, 2_000
  end

  test "answers a heartbeat at once, with the last sequence", context do
    socket = identify()
    ready(socket, context)
    send(socket, {:push, %{op: 1, d: nil}})

    assert_receive {:gateway, ^socket, %{"op" => 1, "d" => 1}}, 2_000
  end

  test "resumes its session when Discord asks it to connect again", context do
    socket = identify()
    ready(socket, context)
    send(socket, {:push, %{op: 0, t: "GUILD_CREATE", s: 5, d: %{id: "G1", channels: []}}})
    send(socket, {:push, %{op: 7, d: nil}})

    assert_receive {:gateway, resumed, %{"op" => 6, "d" => resume}}, 5_000
    refute resumed == socket
    assert resume == %{"token" => "discord-test", "session_id" => "s1", "seq" => 5}
  end

  test "identifies again when Discord won't resume the session", context do
    socket = identify()
    ready(socket, context)
    send(socket, {:push, %{op: 9, d: false}})

    assert_receive {:gateway, again, %{"op" => 2}}, 5_000
    refute again == socket
  end

  test "stops connecting when Discord refuses its token", _context do
    socket = identify()
    send(socket, {:close, 4004})

    refute_receive {:gateway, _socket, %{"op" => 2}}, 2_500
  end

  test "comes back, and connects again, when killed", context do
    socket = identify()
    ready(socket, context)
    Process.exit(context.gateway, :kill)

    assert_receive {:gateway, again, %{"op" => 2}}, 5_000
    refute again == socket
    new = :global.whereis_name({WardrikDiscord.Gateway, context.wardrik, "discord"})
    assert is_pid(new) and new != context.gateway
  end
end

defmodule WardrikDiscord.GatewayEdgesTest do
  use ExUnit.Case, async: false

  import WardrikDiscord.Test.Discord
  import WardrikDiscord.Test.Gateway

  setup :start_gateway
  setup :start_wardrik

  defp identify do
    assert_receive {:gateway, socket, %{"op" => 2}}, 2_000
    socket
  end

  defp ready(socket, context) do
    session = %{session_id: "s1", resume_gateway_url: context.gateway_url, user: %{id: "999"}}
    send(socket, {:push, %{op: 0, t: "READY", s: 1, d: session}})
  end

  @tag heartbeat: 100
  test "sends a heartbeat as often as Discord asks", _context do
    socket = identify()
    assert_receive {:gateway, ^socket, %{"op" => 1}}, 1_000
    assert_receive {:gateway, ^socket, %{"op" => 1}}, 1_000
  end

  @tag heartbeat: 100, ack: false
  test "resumes when a heartbeat goes unanswered", context do
    socket = identify()
    ready(socket, context)

    assert_receive {:gateway, resumed, %{"op" => 6}}, 5_000
    refute resumed == socket
  end

  test "resumes when Discord says the session can be resumed", context do
    socket = identify()
    ready(socket, context)
    send(socket, {:push_raw, {:text, "not json"}})
    send(socket, {:push_raw, {:binary, <<1, 2>>}})
    send(socket, {:push, %{op: 99, d: nil}})
    send(socket, {:push, %{op: 9, d: true}})

    assert_receive {:gateway, resumed, %{"op" => 6}}, 5_000
    send(resumed, {:push, %{op: 0, t: "RESUMED", s: 2, d: %{}}})
    send(resumed, {:push, %{op: 0, t: "TYPING_START", s: 3, d: %{}}})
    send(context.gateway, :something_else)
    assert Process.alive?(context.gateway)
  end

  test "says how to fix a missing intent, and stops connecting", _context do
    socket = identify()
    send(socket, {:close, 4014})
    refute_receive {:gateway, _socket, %{"op" => 2}}, 2_500
  end

  test "connects again after any other close", _context do
    socket = identify()
    send(socket, {:close, 4000})
    assert_receive {:gateway, _again, %{"op" => 2}}, 5_000
  end

  test "waits as a standby, and takes over when the holder goes down", context do
    socket = identify()
    ready(socket, context)

    standby =
      ExUnit.Callbacks.start_supervised!({WardrikDiscord.Gateway, context.channel}, id: :standby)

    refute_receive {:gateway, _socket, %{"op" => 2}}, 300
    Process.exit(context.gateway, :kill)

    assert_receive {:gateway, _again, %{"op" => 2}}, 5_000
    name = {WardrikDiscord.Gateway, context.wardrik, "discord"}
    assert :global.whereis_name(name) in [standby | Process.list()]
  end
end

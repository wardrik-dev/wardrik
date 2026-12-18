defmodule Wardrik.Test.Echo do
  @moduledoc "A channel that tells the test it started, and answers each request with its body."
  @behaviour Wardrik.Channel

  @impl Wardrik.Channel
  def child_spec(opts),
    do: %{id: __MODULE__, start: {Agent, :start_link, [fn -> start(opts) end]}}

  @impl Wardrik.Channel
  def request(%{path: path, body: body, headers: headers}, opts) do
    %{
      status: 200,
      headers: %{"content-type" => "text/plain", "x-channel" => opts[:channel]},
      body: "#{path}: #{body} (#{headers["x-signature"]})"
    }
  end

  defp start(opts) do
    send(opts[:test], {:started, opts[:wardrik], opts[:channel]})
  end
end

defmodule Wardrik.ChannelsTest do
  use ExUnit.Case, async: true

  import Wardrik.Test.Wardrik

  setup context do
    store_name = :"store #{context.test}"
    store = Wardrik.Test.Store.new(store_name)
    name = :"wardrik #{context.test}"
    channels = [slack: {Wardrik.Test.Echo, test: self()}]
    test = self()

    added = fn ->
      [{"refused", {Wardrik.Test.Channel.Refused, []}}, {"kept", {Wardrik.Test.Echo, test: test}}]
    end

    start_supervised!({Wardrik.Store, store})

    start_supervised!(
      {Wardrik,
       Wardrik.new(
         authorizer: {Wardrik.Test.Allow, []},
         resolver: {Wardrik.Test.Owned, name},
         name: name,
         store: store,
         channels: channels,
         added_channels: added
       )}
    )

    %{name: name, scope: Wardrik.as(name, "anonymous")}
  end

  test "says where a channel's chat app can't be added to workspaces", %{name: name} do
    assert Wardrik.Channels.install_url(name, channel: "slack", owner: "acme") ==
             {:error, "The channel slack isn't added to workspaces this way."}
  end

  test "runs each channel it's given", %{name: name} do
    assert_receive {:started, ^name, "slack"}
  end

  test "hands a chat app's request to its channel, as it came", %{scope: scope} do
    request = %{
      "channel" => "slack",
      "path" => "events",
      "body" => "{}",
      "headers" => %{"X-Signature" => "v0=abc"}
    }

    assert run!(scope, "channel.deliver", request) == %{
             "status" => 200,
             "headers" => %{"content-type" => "text/plain", "x-channel" => "slack"},
             "body" => "events: {} (v0=abc)"
           }

    assert assert_refused(scope, "channel.deliver", %{request | "channel" => "teams"}) ==
             :not_found
  end

  test "takes a definition that names it", %{name: name} do
    scope = Wardrik.as(name, "acme/@maria")
    definition = [model: "anthropic:claude-haiku-4-5", channels: ["slack"]]

    assert {:ok, %Wardrik.Agent{id: "acme/triage"}} =
             Wardrik.Agent.define(scope, "acme/triage", definition)
  end

  test "records what a package changes in the audit", %{name: name} do
    scope = Wardrik.as(name, "slack:T1/U2")

    data = %{
      "channel" => "slack",
      "room" => "C1",
      "agent" => %{"id" => "acme/triage"},
      "answers" => "mentions"
    }

    events =
      name
      |> Wardrik.Instance.fetch!()
      |> Wardrik.events()

    assert Wardrik.EventLog.record(events, {"room.bound", "channels/slack/C1", data},
             actor: scope.principal
           ) == :ok

    assert {:ok,
            %Wardrik.Page{events: [%Wardrik.Event{type: "wardrik.room.bound", data: recorded}]}} =
             Wardrik.Audit.list(scope)

    assert recorded["actor"] == %{"id" => "slack:T1/U2"}
  end

  test "hands a channel's options to whoever asks for it by name", %{name: name} do
    assert {:ok, {Wardrik.Test.Echo, opts}} = Wardrik.Channels.fetch(name, "slack")
    assert opts[:channel] == "slack"
    assert opts[:wardrik] == name
    assert {:error, "There's no channel teams here."} = Wardrik.Channels.fetch(name, "teams")
  end

  test "adds a channel while it runs, and removes it", %{name: name, scope: scope} do
    channel = {Wardrik.Test.Echo, test: self()}
    request = %{"channel" => "support", "path" => "events", "body" => "{}", "headers" => %{}}

    assert Wardrik.Channels.add(name, {"support", channel}) == :ok
    assert_receive {:started, ^name, "support"}
    assert %{"status" => 200, "body" => "events: {} ()"} = run!(scope, "channel.deliver", request)

    assert {:ok, %Wardrik.Agent{}} =
             name
             |> Wardrik.as("acme/@maria")
             |> Wardrik.Agent.define("acme/triage",
               model: "anthropic:claude-haiku-4-5",
               channels: ["support"]
             )

    assert Wardrik.Channels.add(name, {"support", channel}) ==
             {:error, "There's a channel support here already."}

    assert Wardrik.Channels.add(name, {"slack", channel}) ==
             {:error, "There's a channel slack here already."}

    assert Wardrik.Channels.remove(name, "support") == :ok
    assert assert_refused(scope, "channel.deliver", request) == :not_found
    assert {:error, _missing} = Wardrik.Channels.fetch(name, "support")

    assert Wardrik.Channels.remove(name, "slack") ==
             {:error, "There's no channel slack that was added here."}
  end

  test "says why an added channel didn't start", %{name: name} do
    assert {:error, "The channel late didn't start: " <> _why} =
             Wardrik.Channels.add(name, {"late", {Wardrik.Test.Channel.Refused, []}})

    assert {:error, _missing} = Wardrik.Channels.fetch(name, "late")
  end

  test "starts the added channels it reads, past one that doesn't start", %{name: name} do
    assert_receive {:started, ^name, "kept"}
    assert {:ok, {Wardrik.Test.Echo, _opts}} = Wardrik.Channels.fetch(name, "kept")
    assert {:error, _missing} = Wardrik.Channels.fetch(name, "refused")

    slots =
      name
      |> Module.concat(ChannelSlots)
      |> Process.whereis()

    ref = Process.monitor(slots)
    Process.exit(slots, :kill)
    assert_receive {:DOWN, ^ref, :process, ^slots, :killed}

    assert_receive {:started, ^name, "kept"}
    assert {:ok, {Wardrik.Test.Echo, _opts}} = Wardrik.Channels.fetch(name, "kept")
  end

  test "an added channel that keeps failing stops alone", %{name: name} do
    assert_receive {:started, ^name, "kept"}
    assert Wardrik.Channels.add(name, {"support", {Wardrik.Test.Echo, test: self()}}) == :ok
    assert_receive {:started, ^name, "support"}

    {:ok, slot} = Wardrik.Channels.Slot.whereis(name, "kept")
    ref = Process.monitor(slot)

    for _kill <- 1..3 do
      kill_adapter(slot)
      assert_receive {:started, ^name, "kept"}
    end

    kill_adapter(slot)
    assert_receive {:DOWN, ^ref, :process, ^slot, :shutdown}
    refute_received {:started, ^name, "kept"}
    assert {:error, _missing} = Wardrik.Channels.fetch(name, "kept")
    assert {:ok, _channel} = Wardrik.Channels.fetch(name, "support")
    assert {:ok, _channel} = Wardrik.Channels.fetch(name, "slack")
  end

  test "starts an added channel again when its slot is killed", %{name: name} do
    assert_receive {:started, ^name, "kept"}
    {:ok, slot} = Wardrik.Channels.Slot.whereis(name, "kept")
    ref = Process.monitor(slot)
    Process.exit(slot, :kill)
    assert_receive {:DOWN, ^ref, :process, ^slot, :killed}

    assert_receive {:started, ^name, "kept"}
    assert {:ok, {Wardrik.Test.Echo, _opts}} = Wardrik.Channels.fetch(name, "kept")
  end

  defp kill_adapter(slot) do
    [{_id, adapter, _type, _modules}] = Supervisor.which_children(slot)
    Process.exit(adapter, :kill)
  end

  test "answers in Elixir", %{scope: scope} do
    assert {:ok, %Wardrik.ChannelResponse{status: 200, body: "actions: hi ()"}} =
             Wardrik.Channel.deliver(scope,
               channel: "slack",
               path: "actions",
               body: "hi",
               headers: %{}
             )
  end
end

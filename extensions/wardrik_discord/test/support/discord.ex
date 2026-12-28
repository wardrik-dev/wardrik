defmodule WardrikDiscord.Test.Tools do
  @moduledoc "A capability with one tool, `echo`."
  @behaviour Wardrik.Capability

  @impl Wardrik.Capability
  def tools(_context, _opts) do
    [
      Wardrik.Tool.new!(
        name: "echo",
        description: "Echoes text",
        schema: [text: [type: :string]],
        run: fn args, _context -> {:ok, Map.get(args, :text, "")} end
      )
    ]
  end
end

defmodule WardrikDiscord.Test.Assistant do
  @moduledoc "Answers every member's direct messages with the agent `:agent`, as your app might."

  @behaviour Wardrik.Chat.Agents

  @impl Wardrik.Chat.Agents
  def find_agent(%Wardrik.Chat.Agents.Request{direct?: true}, opts),
    do: {:ok, Keyword.fetch!(opts, :agent)}

  def find_agent(%Wardrik.Chat.Agents.Request{}, _opts), do: :default
end

defmodule WardrikDiscord.Test.Discord do
  @moduledoc """
  Starts a Wardrik with a Discord channel for a test, in front of a fake Discord that sends the
  test a `{:discord, method, path, body}` message for each request it takes, and a
  `{:discord_host, host, path}` message with the host that the request went to.

  The fake Discord knows the channels `C1` and `D1`, the thread `T9` of `C1`, and the threads it
  was asked to start. Posting in any other channel fails with Unknown Channel. Each message it
  posts gets a new ID, `M1`, `M2` and so on.
  """

  import ExUnit.Callbacks, only: [start_supervised!: 1]

  @model "anthropic:claude-haiku-4-5"
  @bot "999"

  def start_wardrik(context) do
    store = Wardrik.Store.ETS.new(name: :"store #{context.test}")
    name = :"wardrik #{context.test}"
    test = self()
    {:ok, places} = Agent.start_link(fn -> %{threads: MapSet.new(["T9"]), posted: 0} end)

    Req.Test.set_req_test_to_shared(%{})
    gateway_url = Map.get(context, :gateway_url)
    Req.Test.stub(WardrikDiscord.Test.Discord, &discord(&1, test, places, gateway_url))

    discord =
      [
        token: "discord-test",
        owner: "acme",
        identities: {Wardrik.Test.Channel.Members, members: Wardrik.Test.Channel.members()},
        req_options: [plug: {Req.Test, WardrikDiscord.Test.Discord}, retry: false]
      ]
      |> Keyword.merge(Map.get(context, :discord, []))
      |> Enum.reject(fn {_key, value} -> is_nil(value) end)

    start_supervised!({Wardrik.Store, store})

    start_supervised!(
      {Wardrik,
       Wardrik.new(
         authorizer: {Wardrik.Test.Deciders, []},
         resolver: {Wardrik.Test.Owned, {name, channels: %{"discord" => "app"}}},
         name: name,
         store: store,
         vault_keys: [Wardrik.Vault.generate_key()],
         channels: [discord: {WardrikDiscord, discord}],
         capabilities: [tools: WardrikDiscord.Test.Tools],
         policies: [careful: [ask: ["echo"]]],
         notify: Map.get(context, :notify, []),
         defaults: %{"retries" => %{"attempts" => 0, "on_exhausted" => "fail"}}
       )}
    )

    owner = Wardrik.as(name, "acme/@maria")
    {:ok, channel} = Wardrik.Test.Channel.fetch(name, "discord")
    gateway = :global.whereis_name({WardrikDiscord.Gateway, name, "discord"})
    if gateway_url == nil, do: start_session(gateway)
    %{wardrik: name, owner: owner, channel: channel, gateway: gateway}
  end

  defp start_session(:undefined), do: :ok

  defp start_session(gateway) do
    send(
      gateway,
      {:dispatch, "READY",
       %{
         "session_id" => "s1",
         "resume_gateway_url" => "wss://gateway.invalid",
         "user" => %{"id" => @bot}
       }, 1}
    )

    send(
      gateway,
      {:dispatch, "GUILD_CREATE",
       %{
         "id" => "G1",
         "channels" => [%{"id" => "C1", "type" => 0, "parent_id" => nil}],
         "threads" => [%{"id" => "T9", "type" => 11, "parent_id" => "C1"}]
       }, 2}
    )
  end

  def define(owner, id, fields \\ []) do
    {:ok, _agent} = Wardrik.Agent.define(owner, id, [model: @model] ++ fields)
    :ok
  end

  @doc "Sends the gateway a `MESSAGE_CREATE` event."
  def post(context, message), do: send(context.gateway, {:dispatch, "MESSAGE_CREATE", message, 3})

  @doc "Sends the gateway an `INTERACTION_CREATE` event."
  def press(context, interaction),
    do: send(context.gateway, {:dispatch, "INTERACTION_CREATE", interaction, 4})

  @doc "Returns a message posted in a server's channel `C1` by member `U3`, unless opts say otherwise."
  def message(content, id, opts \\ []) do
    user = Keyword.get(opts, :user, "U3")

    base = %{
      "type" => 0,
      "id" => id,
      "channel_id" => "C1",
      "guild_id" => "G1",
      "content" => content,
      "author" => %{"id" => user, "username" => user},
      "member" => %{"nick" => nil},
      "mentions" => if(String.contains?(content, "<@#{@bot}>"), do: [%{"id" => @bot}], else: [])
    }

    opts
    |> Keyword.delete(:user)
    |> Map.new(fn {key, value} -> {Atom.to_string(key), value} end)
    |> then(&Map.merge(base, &1))
  end

  @doc "Returns a direct message from member `U3` to the bot."
  def direct(content, id) do
    content
    |> message(id, channel_id: "D1")
    |> Map.delete("guild_id")
    |> Map.delete("member")
  end

  @doc "Returns a press of the button `custom_id` by `user`, on `message` in `channel`."
  def build_press(custom_id, user, opts \\ []) do
    %{
      "id" => "I#{System.unique_integer([:positive])}",
      "token" => "tok",
      "type" => 3,
      "guild_id" => "G1",
      "channel_id" => Keyword.get(opts, :channel, "C1"),
      "member" => %{"user" => %{"id" => user, "username" => user}, "nick" => nil},
      "data" => Map.merge(%{"custom_id" => custom_id}, Keyword.get(opts, :data, %{})),
      "message" => Keyword.get(opts, :message, %{"content" => "", "components" => []})
    }
  end

  @doc "Returns a submitted note form, with `note` in its text input."
  def build_form(custom_id, user, note) do
    custom_id
    |> build_press(user)
    |> Map.put("type", 5)
    |> Map.put("data", %{
      "custom_id" => custom_id,
      "components" => [
        %{"type" => 18, "component" => %{"type" => 4, "custom_id" => "note", "value" => note}}
      ]
    })
  end

  @doc "Returns the `custom_id`s of the buttons in `components`."
  def list_buttons(components) do
    for row <- components, button <- row["components"], do: button["custom_id"] || button["url"]
  end

  def answers(responses) do
    {:ok, queue} = Agent.start_link(fn -> responses end)

    Mimic.stub(ReqLLM.StreamResponse, :process_stream, fn response, _opts -> {:ok, response} end)

    Mimic.stub(ReqLLM, :stream_text, fn _model, _messages, _opts ->
      {:ok, Agent.get_and_update(queue, fn [next | rest] -> {next, rest} end)}
    end)
  end

  def answer(text), do: response(ReqLLM.Context.assistant(text))

  def calling(id, name, args),
    do:
      response(
        ReqLLM.Context.assistant("",
          tool_calls: [ReqLLM.ToolCall.new(id, name, JSON.encode!(args))]
        )
      )

  defp response(message),
    do: %ReqLLM.Response{id: "resp", model: "test", context: nil, message: message}

  defp discord(conn, test, places, gateway_url) do
    {:ok, body, conn} = Plug.Conn.read_body(conn)
    params = if body == "", do: nil, else: JSON.decode!(body)
    parts = Enum.drop(conn.path_info, 2)
    path = Enum.map_join(parts, &("/" <> &1))
    send(test, {:discord, conn.method, path, params})
    send(test, {:discord_host, conn.host, path})
    {status, reply} = reply_as(conn, parts, params, {places, gateway_url})
    send_reply(conn, status, reply)
  end

  defp reply_as(conn, parts, params, context) do
    case Plug.Conn.get_req_header(conn, "authorization") do
      ["Bot refused"] -> {401, %{code: 0, message: "401: Unauthorized"}}
      _token -> reply(conn.method, parts, params, context)
    end
  end

  defp send_reply(conn, status, nil), do: Plug.Conn.send_resp(conn, status, "")

  defp send_reply(conn, status, json) do
    conn
    |> Plug.Conn.put_status(status)
    |> Req.Test.json(json)
  end

  defp reply("GET", ["gateway", "bot"], _params, {_places, nil}),
    do: {401, %{code: 0, message: "401: Unauthorized"}}

  defp reply("GET", ["gateway", "bot"], _params, {_places, url}), do: {200, %{url: url}}

  defp reply("GET", ["users", "@me"], _params, _places),
    do: {200, %{id: @bot, username: "helper"}}

  defp reply("GET", ["channels", _room, "messages", "M" <> _id], _params, _places),
    do: {200, %{content: "<@#{@bot}>"}}

  defp reply("GET", ["channels", _room, "messages", "lost"], _params, _places),
    do: {404, %{code: 10_008, message: "Unknown Message"}}

  defp reply("PATCH", ["channels", _place, "messages", "gone"], _params, _places),
    do: {404, %{code: 10_008, message: "Unknown Message"}}

  defp reply("PATCH", ["channels", _place, "messages", "broken"], _params, _places),
    do: {500, nil}

  defp reply("GET", ["users", "@me", "guilds"], _params, _places), do: {200, [%{id: "G1"}]}

  defp reply("GET", ["guilds", "G1", "channels"], _params, _places),
    do:
      {200,
       [
         %{id: "C1", name: "general", type: 0},
         %{id: "V1", name: "general", type: 2}
       ]}

  defp reply("GET", ["channels", "T8"], _params, _places),
    do: {200, %{id: "T8", type: 11, parent_id: "C1"}}

  defp reply("GET", ["channels", "D1"], _params, _places), do: {200, %{id: "D1", type: 1}}

  defp reply("GET", ["channels", id], _params, _places),
    do: {200, %{id: id, type: 0, guild_id: "G1"}}

  defp reply("GET", ["guilds", "G1", "roles"], _params, _places),
    do:
      {200,
       [
         %{id: "R1", name: "Oncall"},
         %{id: "R9", name: "Wardrik", managed: true, tags: %{bot_id: @bot}},
         %{id: "G1", name: "@everyone"}
       ]}

  defp reply("GET", ["channels", _room, "messages", _id], _params, _places),
    do: {200, %{content: "<@999> how much Barolo is left?"}}

  defp reply("POST", ["channels", place, "messages"], _params, {places, _url}) do
    if known?(places, place) do
      posted = Agent.get_and_update(places, &{&1.posted + 1, %{&1 | posted: &1.posted + 1}})
      {200, %{id: "M#{posted}", channel_id: place}}
    else
      {404, %{code: 10_003, message: "Unknown Channel"}}
    end
  end

  defp reply("POST", ["channels", _room, "messages", thread, "threads"], _params, {places, _url}) do
    Agent.update(places, &%{&1 | threads: MapSet.put(&1.threads, thread)})
    {201, %{id: thread}}
  end

  defp reply("PATCH", ["channels", place, "messages", id], _params, _places),
    do: {200, %{id: id, channel_id: place}}

  defp reply(_method, _path, _params, _places), do: {204, nil}

  defp known?(places, place),
    do: place in ["C1", "D1"] or Agent.get(places, &MapSet.member?(&1.threads, place))
end

defmodule WardrikDiscord.Test.Gateway do
  @moduledoc """
  A fake Discord gateway on a local port. It says hello, answers heartbeats, and sends the test
  `{:gateway, pid, frame}` for each frame it takes. Send its `pid` `{:push, frame}` to send a
  frame, `{:push_raw, frame}` to send a WebSocket frame as it is, or `{:close, code}` to close.

  The test's `:heartbeat` sets the interval it asks for, and `ack: false` leaves heartbeats
  unanswered.
  """

  @behaviour WebSock

  import ExUnit.Callbacks, only: [start_supervised!: 1]

  def start_gateway(context) do
    state = %{
      test: self(),
      ack: Map.get(context, :ack, true),
      heartbeat: Map.get(context, :heartbeat, 60_000)
    }

    plug = fn conn, _opts ->
      WebSockAdapter.upgrade(conn, __MODULE__, state, [])
    end

    server = start_supervised!({Bandit, plug: plug, port: 0, ip: :loopback, startup_log: false})
    {:ok, {_ip, port}} = ThousandIsland.listener_info(server)
    %{gateway_url: "ws://127.0.0.1:#{port}"}
  end

  @impl WebSock
  def init(state) do
    hello = JSON.encode!(%{op: 10, d: %{heartbeat_interval: state.heartbeat}})
    {:push, {:text, hello}, state}
  end

  @impl WebSock
  def handle_in({text, opcode: :text}, state) do
    frame = JSON.decode!(text)
    send(state.test, {:gateway, self(), frame})
    answer(frame, state)
  end

  defp answer(%{"op" => 1}, %{ack: true} = state), do: {:push, {:text, ~s({"op":11})}, state}
  defp answer(_frame, state), do: {:ok, state}

  @impl WebSock
  def handle_info({:push, frame}, state), do: {:push, {:text, JSON.encode!(frame)}, state}
  def handle_info({:push_raw, frame}, state), do: {:push, frame, state}
  def handle_info({:close, code}, state), do: {:stop, :normal, {code, "closed"}, state}
end

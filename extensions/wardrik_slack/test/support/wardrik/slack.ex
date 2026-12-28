defmodule WardrikSlack.Test.Wardrik.Tools do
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

defmodule WardrikSlack.Test.Wardrik do
  @moduledoc """
  Starts a Wardrik with a Slack channel for a test, in front of a fake Slack that sends the test
  a `{:slack, method, params}` message for each call it takes.
  """

  import ExUnit.Callbacks, only: [start_supervised!: 1]

  @model "anthropic:claude-haiku-4-5"
  @people %{"U1" => "maria", "U2" => "jon", "U3" => "ana"}

  def start_wardrik(context) do
    store = Wardrik.Store.ETS.new(name: :"store #{context.test}")
    name = :"wardrik #{context.test}"
    test = self()

    Req.Test.set_req_test_to_shared(%{})
    Req.Test.stub(WardrikSlack.Test.Slack, &slack(&1, test))

    slack =
      [
        token: "xoxb-test",
        signing_secret: "s3cret",
        owner: "acme",
        identities: {Wardrik.Test.Channel.Members, members: Wardrik.Test.Channel.members()},
        req_options: [plug: {Req.Test, WardrikSlack.Test.Slack}, retry_delay: 0]
      ]
      |> Keyword.merge(Map.get(context, :slack, []))
      |> Enum.reject(fn {_key, value} -> is_nil(value) end)

    start_supervised!({Wardrik.Store, store})

    start_supervised!(
      {Wardrik,
       Wardrik.new(
         authorizer: {Wardrik.Test.Deciders, []},
         resolver: {Wardrik.Test.Owned, {name, channels: %{"slack" => "T1"}}},
         name: name,
         store: store,
         vault_keys: [Wardrik.Vault.generate_key()],
         channels: [slack: {WardrikSlack, slack}],
         capabilities: [tools: WardrikSlack.Test.Wardrik.Tools],
         policies: [careful: [ask: ["echo"]]],
         notify: Map.get(context, :notify, []),
         defaults: %{"retries" => %{"attempts" => 0, "on_exhausted" => "fail"}}
       )}
    )

    owner = Wardrik.as(name, "acme/@maria")

    {:ok, channel} = Wardrik.Test.Channel.fetch(name, "slack")

    %{wardrik: name, owner: owner, channel: channel}
  end

  def define(owner, id, fields \\ []) do
    {:ok, _agent} = Wardrik.Agent.define(owner, id, [model: @model] ++ fields)
    :ok
  end

  @doc "Sends Slack's signed request to the channel, through the Wardrik, and returns the answer."
  def deliver(context, path, body, opts \\ []) do
    at = Keyword.get(opts, :at, System.os_time(:second))
    secret = Keyword.get(opts, :secret, "s3cret")

    headers = %{
      "x-slack-request-timestamp" => Integer.to_string(at),
      "x-slack-signature" => WardrikSlack.HTTP.signature(secret, at, body)
    }

    scope = Wardrik.as(context.wardrik, "anonymous")

    {:ok, answer} =
      Wardrik.Channel.deliver(scope,
        channel: Keyword.get(opts, :channel, "slack"),
        path: path,
        body: body,
        headers: headers
      )

    answer
  end

  def event(context, event),
    do:
      deliver(
        context,
        "events",
        JSON.encode!(%{
          type: "event_callback",
          team_id: "T1",
          authorizations: [%{user_id: "UBOT"}],
          event: event
        })
      )

  def press(context, payload),
    do:
      deliver(
        context,
        "actions",
        URI.encode_query(%{payload: JSON.encode!(Map.put_new(payload, :team, %{id: "T1"}))})
      )

  def message(text, ts, opts \\ []) do
    Map.merge(
      %{
        type: "message",
        channel: "C1",
        channel_type: "channel",
        user: Keyword.get(opts, :user, "U3"),
        text: text,
        ts: ts
      },
      Map.new(Keyword.delete(opts, :user))
    )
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

  defp slack(conn, test) do
    {:ok, body, conn} = Plug.Conn.read_body(conn)
    params = params(conn, body)
    method = method(conn)
    send(test, {:slack, method, params})
    Req.Test.json(conn, reply(method, params))
  end

  defp method(%Plug.Conn{host: "slack.com", path_info: ["api", method]}), do: method
  defp method(%Plug.Conn{request_path: path}), do: {:respond, path}

  defp params(conn, body) do
    case Plug.Conn.get_req_header(conn, "content-type") do
      ["application/json" <> _rest] -> JSON.decode!(body)
      _form -> URI.decode_query(body)
    end
  end

  defp reply("users.info", %{"user" => id}) do
    name = Map.get(@people, id, "someone")

    %{
      ok: true,
      user: %{id: id, name: name, profile: %{display_name: name}}
    }
  end

  defp reply("chat.postMessage", %{"channel" => channel}),
    do: %{ok: true, channel: channel, ts: "9.9"}

  defp reply("chat.startStream", %{"thread_ts" => "3." <> _rest}),
    do: %{ok: false, error: "not_allowed_token_type"}

  defp reply("chat.startStream", _params), do: %{ok: true, ts: "9.8"}

  defp reply("apps.connections.open", _params), do: %{ok: false, error: "invalid_auth"}
  defp reply("auth.test", _params), do: %{ok: true, user: "wardrik", team: "Acme"}

  defp reply("oauth.v2.access", %{"code" => "good"}),
    do: %{
      ok: true,
      access_token: "xoxb-globex",
      team: %{id: "T7", name: "Globex"},
      bot_user_id: "UBOT"
    }

  defp reply("oauth.v2.access", _params), do: %{ok: false, error: "invalid_code"}
  defp reply(_method, _params), do: %{ok: true}
end

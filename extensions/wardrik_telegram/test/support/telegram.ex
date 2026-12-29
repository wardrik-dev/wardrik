defmodule WardrikTelegram.Test.Tools do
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

defmodule WardrikTelegram.Test.Members do
  @moduledoc "Names the members of the test's chats by their Telegram user IDs."

  @doc "Returns the members: `1` and `3` may decide calls, and `2` may only read."
  def members do
    for {id, member} <- Wardrik.Test.Channel.members(), into: %{} do
      {String.trim_leading(id, "U"), member}
    end
  end
end

defmodule WardrikTelegram.Test.Assistant do
  @moduledoc "Answers every member's private chat with the agent `:agent`, as your app might."

  @behaviour Wardrik.Chat.Agents

  @impl Wardrik.Chat.Agents
  def find_agent(%Wardrik.Chat.Agents.Request{direct?: true}, opts),
    do: {:ok, Keyword.fetch!(opts, :agent)}

  def find_agent(%Wardrik.Chat.Agents.Request{}, _opts), do: :default
end

defmodule WardrikTelegram.Test.Telegram do
  @moduledoc """
  Starts a Wardrik with a Telegram channel for a test, in front of a fake Telegram that sends the
  test a `{:telegram, method, params}` message for each request it takes, except `getUpdates`, and a
  `{:telegram_host, host}` message with the host that `getMe` went to.

  A `{:polled, offset}` message says that the bot asked for updates from a new `offset` on.
  `push/3` queues an update, which the next `getUpdates` returns. Each message the bot sends gets a
  new ID, from 1001 on. A chat with the ID `-404` doesn't exist. A rich message that contains
  `REFUSED` is refused.
  """

  import ExUnit.Callbacks, only: [start_supervised!: 1]

  @model "anthropic:claude-haiku-4-5"
  @group -100_7

  def start_wardrik(context) do
    store = Wardrik.Store.ETS.new(name: :"store #{context.test}")
    name = :"wardrik #{context.test}"
    test = self()

    state = %{updates: [], sent: 1_000, polls: Map.get(context, :polls, []), offset: nil}
    fake = start_supervised!({Agent, fn -> state end})

    telegram =
      [
        token: "1:telegram-test",
        owner: "acme",
        identities:
          {Wardrik.Test.Channel.Members, members: WardrikTelegram.Test.Members.members()},
        req_options: [plug: &telegram(&1, test, fake), retry: false]
      ]
      |> Keyword.merge(Map.get(context, :telegram, []))
      |> Enum.reject(fn {_key, value} -> is_nil(value) end)

    start_supervised!({Wardrik.Store, store})

    start_supervised!(
      {Wardrik,
       Wardrik.new(
         authorizer: {Wardrik.Test.Deciders, []},
         resolver: {Wardrik.Test.Owned, {name, channels: %{"telegram" => "app"}}},
         name: name,
         store: store,
         vault_keys: [Wardrik.Vault.generate_key()],
         channels: [telegram: {WardrikTelegram, telegram}],
         capabilities: [tools: WardrikTelegram.Test.Tools],
         policies: [careful: [ask: ["echo"]]],
         notify: Map.get(context, :notify, []),
         defaults: %{"retries" => %{"attempts" => 0, "on_exhausted" => "fail"}}
       )}
    )

    {:ok, channel} = Wardrik.Test.Channel.fetch(name, "telegram")
    {:ok, workspace} = WardrikTelegram.workspace(channel)

    %{
      wardrik: name,
      owner: Wardrik.as(name, "acme/@maria"),
      channel: channel,
      workspace: workspace,
      fake: fake
    }
  end

  def define(owner, id, fields \\ []) do
    {:ok, _agent} = Wardrik.Agent.define(owner, id, [model: @model] ++ fields)
    :ok
  end

  @doc "Queues an update of `kind`, such as `message`, for the bot."
  def push(context, kind, data) do
    update = %{"update_id" => System.unique_integer([:positive, :monotonic]), kind => data}
    Agent.update(context.fake, &%{&1 | updates: &1.updates ++ [update]})
  end

  @doc "Returns a message in the group from user 3, unless opts say otherwise."
  def message(text, id, opts \\ []) do
    base = %{
      "message_id" => id,
      "text" => text,
      "chat" => %{"id" => @group, "type" => "supergroup"},
      "from" => build_user(Keyword.get(opts, :user, 3))
    }

    opts
    |> Keyword.delete(:user)
    |> Map.new(fn {key, value} -> {Atom.to_string(key), value} end)
    |> then(&Map.merge(base, &1))
  end

  @doc "Returns a message in the private chat of user 3, unless opts say otherwise."
  def private(text, id, opts \\ []) do
    user = Keyword.get(opts, :user, 3)
    message(text, id, [chat: %{"id" => user, "type" => "private"}] ++ opts)
  end

  @doc "Returns a press of the button with `data` by `user`, in the group unless opts say otherwise."
  def build_press(data, user, opts \\ []) do
    %{
      "id" => "q#{System.unique_integer([:positive])}",
      "from" => build_user(user),
      "data" => data,
      "message" => %{
        "message_id" => Keyword.get(opts, :id, 1_001),
        "chat" => Keyword.get(opts, :chat, %{"id" => @group, "type" => "supergroup"}),
        "reply_markup" => %{"inline_keyboard" => Keyword.get(opts, :rows, [])}
      }
    }
  end

  defp build_user(id), do: %{"id" => id, "is_bot" => false, "first_name" => "User #{id}"}

  @doc "Returns the data or the URL of each button in `params`."
  def list_buttons(%{"reply_markup" => %{"inline_keyboard" => rows}}) do
    for row <- rows, button <- row, do: button["callback_data"] || button["url"]
  end

  @doc "Waits a moment, which is how Telegram holds a request for updates when there are none."
  def wait do
    receive do
    after
      10 -> :ok
    end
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

  defp telegram(conn, test, fake) do
    {:ok, body, conn} = Plug.Conn.read_body(conn)
    ["bot" <> token, method] = conn.path_info
    params = JSON.decode!(body)
    if method == "getMe", do: send(test, {:telegram_host, conn.host})
    if method != "getUpdates", do: send(test, {:telegram, method, params})

    if method == "getUpdates", do: note_offset(params["offset"], test, fake)
    {status, reply} = reply_as(token, method, params, fake)

    conn
    |> Plug.Conn.put_status(status)
    |> Req.Test.json(reply)
  end

  defp note_offset(offset, test, fake) do
    before = Agent.get_and_update(fake, &{&1.offset, %{&1 | offset: offset}})
    if before != offset, do: send(test, {:polled, offset})
  end

  defp reply_as("refused", _method, _params, _fake), do: fail(401, "Unauthorized")
  defp reply_as(_token, method, params, fake), do: reply(method, params, fake)

  defp reply("getMe", _params, _fake),
    do: succeed(%{id: 999, is_bot: true, username: "helper_bot", first_name: "Helper"})

  defp reply("getUpdates", %{"offset" => offset}, fake) do
    case Agent.get_and_update(fake, &take_poll(&1, offset)) do
      {:updates, []} ->
        wait()
        succeed([])

      {:updates, updates} ->
        succeed(updates)

      {:fail, code, why} ->
        fail(code, why)
    end
  end

  defp reply("sendMessage", %{"chat_id" => "-404"}, _fake),
    do: fail(400, "Bad Request: chat not found")

  defp reply("sendRichMessage", %{"rich_message" => %{"markdown" => markdown}} = params, fake) do
    if markdown =~ "REFUSED",
      do: fail(400, "Bad Request: can't parse rich message"),
      else: send_message(params, fake)
  end

  defp reply("sendMessage", params, fake), do: send_message(params, fake)

  defp reply("editMessageText", %{"message_id" => 4}, _fake),
    do: fail(400, "Bad Request: message is not modified: it's the same")

  defp reply("editMessageText", %{"message_id" => 5}, _fake),
    do: fail(400, "Bad Request: message to edit not found")

  defp reply(_method, _params, _fake), do: succeed(true)

  defp take_poll(%{polls: [failure | rest]} = fake, _offset),
    do: {failure, %{fake | polls: rest}}

  defp take_poll(%{updates: updates} = fake, offset) do
    left = Enum.reject(updates, &(&1["update_id"] < offset))
    {{:updates, left}, %{fake | updates: left}}
  end

  defp send_message(params, fake) do
    id = Agent.get_and_update(fake, &{&1.sent + 1, %{&1 | sent: &1.sent + 1}})
    succeed(%{message_id: id, chat: %{id: find_chat(params)}})
  end

  defp find_chat(%{"chat_id" => "@updates"}), do: @group
  defp find_chat(%{"chat_id" => chat}), do: String.to_integer(chat)
  defp find_chat(_ephemeral), do: @group

  defp succeed(result), do: {200, %{ok: true, result: result}}

  defp fail(code, why), do: {code, %{ok: false, error_code: code, description: why}}
end

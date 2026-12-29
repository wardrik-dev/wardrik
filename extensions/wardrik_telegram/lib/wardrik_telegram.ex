defmodule WardrikTelegram do
  @schema NimbleOptions.new!(
            req_options: [
              type: :keyword_list,
              default: [],
              doc: "Merged into every request to Telegram."
            ],
            signing_secret: [
              type: {:or, [:string, nil]},
              doc: """
              Takes Telegram's updates from a relay over HTTP, at `/v1/channels/{channel}/events`,
              in place of asking Telegram for them. The relay signs each update with this secret.
              See `WardrikTelegram.Relay`.
              """
            ],
            api_url: [
              type: :string,
              doc: """
              Where the bot calls Telegram's Bot API. `https://api.telegram.org` unless set. Set it
              for a Bot API server of your own, or for a relay that serves the API.
              """
            ]
          )

  # The moduledoc lists the options from the schema above.
  # credo:disable-for-next-line Credo.Check.Readability.StrictModuleLayout
  @moduledoc """
  Lets people talk to your agents in Telegram. A person writes to the bot in a private chat, or
  mentions it in a group, and the agent answers there. When an agent needs approval for a call, it
  asks in the same conversation, with Approve and Deny buttons.

  The channel goes in the `:channels` option of your runtime. `:identities` names the module that
  says which user of your app a member is, so that your authorizer can check what they may do: see
  `Wardrik.Chat.Identities`. [Chat apps](https://hexdocs.pm/wardrik/chat.html) goes through the
  setup.

      config :my_app, MyApp.AgentRuntime,
        channels: [
          telegram:
            {WardrikTelegram,
             token: "123456:ABC...",
             owner: "acme",
             identities: {MyApp.ChatMembers, []}}
        ]

  The bot asks Telegram for its messages, so it needs no public address. See
  `WardrikTelegram.Poller`. With `:signing_secret`, the bot takes its messages from a relay over
  HTTP instead. See `WardrikTelegram.Relay`.

  ## Options

  Takes `Wardrik.Chat`'s options, with the bot's token as `:token`, and these:

  #{NimbleOptions.docs(@schema)}

  ## Where agents answer

    * In a private chat with the bot, the agent the channel's `:agents` names answers. The chat is
      one conversation.
    * In a group, the first mention of the bot binds the group to an agent. See
      `WardrikTelegram.Rooms`. A conversation there is a chain of replies: a reply to any of its
      messages goes on with it. See `WardrikTelegram.Threads`.

  Telegram's chat IDs are the same everywhere, so the channel has a single workspace,
  `#{inspect("app")}`.

  ## In the chat

    * A private chat shows each step an agent takes, in one message that goes away when the reply
      comes. A group shows that the bot is typing. See `WardrikTelegram.Progress`.
    * Telegram lays out the Markdown of a reply, such as headings, lists, tables and code.
    * A reply offers the questions its run suggested as buttons. See `WardrikTelegram.NextSteps`.
    * Each reply has thumbs up and down buttons. A press is recorded as `wardrik.run.rated` in
      the conversation's log. See `WardrikTelegram.Feedback`.
    * A message the agent takes gets 👀, until it's answered.
    * `/stop` stops what the agent is doing. See `WardrikTelegram.Commands`.

  The channel doesn't show the surfaces that an agent makes with the tool `show`.
  """

  use Wardrik.Chat

  alias Wardrik.Chat.Channel
  alias Wardrik.Chat.Outbound
  alias Wardrik.Chat.Workspace
  alias WardrikTelegram.API
  alias WardrikTelegram.Bot
  alias WardrikTelegram.Feedback
  alias WardrikTelegram.Keyboard
  alias WardrikTelegram.Messages
  alias WardrikTelegram.NextSteps
  alias WardrikTelegram.Notices
  alias WardrikTelegram.Progress
  alias WardrikTelegram.Text
  alias WardrikTelegram.Threads
  alias WardrikTelegram.Waiting

  @workspace "app"
  @longest_reason 3_000

  @doc """
  Returns the `NimbleOptions` schema of the options that `WardrikTelegram` takes beyond the options
  of `Wardrik.Chat`.
  """
  @spec schema() :: NimbleOptions.t()
  def schema, do: @schema

  @doc """
  Answers a request sent to the channel over HTTP. Only a relay sends one, to a channel with
  `:signing_secret`. See `WardrikTelegram.Relay`.
  """
  @impl Wardrik.Channel
  def request(request, opts) do
    __MODULE__
    |> Wardrik.Chat.channel(opts)
    |> WardrikTelegram.Relay.request(request)
  end

  @impl Wardrik.Chat
  def children(%Channel{options: options} = channel) do
    NimbleOptions.validate!(options, @schema)
    [{Task.Supervisor, name: tasks(channel)}, {choose_receiver(options), channel}]
  end

  defp choose_receiver(options) do
    if Keyword.get(options, :signing_secret),
      do: WardrikTelegram.Relay,
      else: WardrikTelegram.Poller
  end

  @doc "Returns the channel's one workspace, in which every chat of the bot is reached."
  @spec workspace(Channel.t()) :: {:ok, Workspace.t()} | :error
  def workspace(channel), do: Wardrik.Chat.workspace(channel, @workspace)

  @doc "Returns the name of the task supervisor that handles what Telegram sends the channel."
  @spec tasks(Channel.t()) :: atom()
  def tasks(%Channel{wardrik: wardrik, name: name}),
    do: Module.concat([wardrik, "Channels", name, "Tasks"])

  @doc """
  Checks the bot's token with Telegram, and returns the links that open a chat with the bot and add
  it to a group.

      WardrikTelegram.check(token: "123456:ABC...")
      #=> {:ok, "posts as @helper_bot; start a chat with it at https://t.me/helper_bot, or ..."}

      WardrikTelegram.check(token: "wrong")
      #=> {:error, "Telegram refused its token: Unauthorized (401)"}
  """
  @spec check(keyword()) :: {:ok, String.t()} | {:error, String.t()}
  def check(opts) do
    req_options = [retry: false] ++ Keyword.get(opts, :req_options, [])
    args = [token: opts[:token] || "", req_options: req_options] ++ Keyword.take(opts, [:api_url])

    case API.request("getMe", args) do
      {:ok, me} ->
        {:ok, describe_links(Bot.build(me))}

      {:error, why} ->
        {:error, "Telegram refused its token: #{API.describe_error(why)}"}
    end
  end

  defp describe_links(%Bot{username: username}),
    do:
      "posts as @#{username}; start a chat with it at https://t.me/#{username}, or add it to a " <>
        "group at https://t.me/#{username}?startgroup=true"

  @doc "Says how the channel takes what Telegram sends, for a check of the deployment's settings."
  @spec describe(keyword()) :: {:ok, String.t()}
  def describe(opts) do
    if Keyword.get(opts, :signing_secret),
      do: {:ok, "takes Telegram's updates from a relay over HTTP"},
      else: {:ok, "asks Telegram for its updates"}
  end

  @impl Wardrik.Chat
  def deliver(%Outbound{} = outbound, channel) do
    {:ok, workspace} = workspace(channel)
    post(workspace, outbound)
  end

  defp post(workspace, %Outbound{body: {:progress, _steps}} = outbound),
    do: Progress.show(workspace, outbound)

  defp post(workspace, %Outbound{body: {:stopped, answering}} = outbound) do
    :ok = Progress.remove(workspace, outbound)
    Messages.unmark(workspace, outbound, answering)
  end

  defp post(workspace, %Outbound{body: {:reply, text, answering}} = outbound) do
    place = place(outbound)

    rows =
      NextSteps.rows(workspace, outbound.prompts, place) ++ Feedback.rows(workspace, outbound)

    replied = Enum.take(answering, -1)
    opts = [rows: rows] ++ place ++ Enum.map(replied, &{:reply_to, &1})

    with :ok <- Threads.post_markdown(workspace, fill_reply(text), opts) do
      :ok = Progress.remove(workspace, outbound)
      Messages.unmark(workspace, outbound, answering)
    end
  end

  defp post(workspace, %Outbound{body: {:waiting, calls}} = outbound) do
    heading = "Waiting for someone to #{Waiting.describe_asks(calls)}."
    messages = Waiting.messages(workspace, calls, heading: heading)

    with :ok <- post_all(messages, workspace, outbound),
         do: Progress.remove(workspace, outbound)
  end

  defp post(workspace, %Outbound{body: {:failed, reason}} = outbound) do
    why =
      reason
      |> Text.clip(@longest_reason)
      |> Text.escape()

    message = Keyboard.message("⚠️ It stopped with an error: " <> why, [])

    with :ok <- post_all([message], workspace, outbound),
         do: Progress.remove(workspace, outbound)
  end

  defp post(workspace, %Outbound{body: {:notice, notice}, room: room}) do
    if shown?(workspace, notice),
      do: {:skip, "but its turn was in a Telegram chat, which shows it"},
      else: Notices.post(workspace, notice, room: room)
  end

  defp post(workspace, %Outbound{body: {:said, said}} = outbound) do
    message = Keyboard.message("<i>" <> Text.escape(said) <> "</i>", [])
    post_all([message], workspace, outbound)
  end

  defp post(_workspace, %Outbound{body: {:surface, _id, _messages}}),
    do: {:skip, "because Telegram doesn't show surfaces"}

  defp shown?(workspace, notice), do: Workspace.thread?(workspace, notice.conversation)

  defp fill_reply(""), do: "*It answered nothing.*"
  defp fill_reply(text), do: text

  defp place(%Outbound{room: room, thread: thread}), do: [room: room, thread: thread]

  defp post_all(messages, workspace, outbound) do
    Enum.reduce_while(messages, :ok, fn message, :ok ->
      case Threads.post(workspace, message, place(outbound)) do
        {:ok, _posted} -> {:cont, :ok}
        {:error, reason} -> {:halt, {:error, reason}}
      end
    end)
  end
end

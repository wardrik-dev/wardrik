defmodule WardrikDiscord do
  @schema NimbleOptions.new!(
            message_content: [
              type: :boolean,
              default: true,
              doc: """
              Whether the bot reads the text of every message in a server, which Discord calls the
              Message Content intent. Turn it on under **Bot** in the app's settings too. Without it,
              the bot reads only messages that mention it and direct messages, so replies in a thread
              must mention the bot, and a room can't answer every message.
              """
            ],
            req_options: [
              type: :keyword_list,
              default: [],
              doc: "Merged into every request to Discord."
            ],
            signing_secret: [
              type: {:or, [:string, nil]},
              doc: """
              Takes Discord's events from a relay over HTTP, at `/v1/channels/{channel}/events`, in
              place of the gateway. The relay signs each event with this secret. See
              `WardrikDiscord.Relay`.
              """
            ],
            api_url: [
              type: :string,
              doc: """
              Where the bot calls Discord's API. `https://discord.com/api/v10` unless set. A relay
              that serves the API sets it, and gives the bot a token of its own in place of the
              bot's.
              """
            ]
          )

  # The moduledoc lists the options from the schema above.
  # credo:disable-for-next-line Credo.Check.Readability.StrictModuleLayout
  @moduledoc """
  Lets people talk to your agents in Discord. A person mentions the bot in a channel and the agent
  answers in a thread, or they send the bot a direct message. When an agent needs approval for a
  call, it asks in the same conversation, with Approve and Deny buttons.

  The channel goes in the `:channels` option of your runtime. `:identities` names the module that
  says which user of your app a member is, so that your authorizer can check what they may do: see
  `Wardrik.Chat.Identities`. [Chat apps](https://hexdocs.pm/wardrik/chat.html) goes through the
  setup.

      config :my_app, MyApp.AgentRuntime,
        channels: [
          discord:
            {WardrikDiscord,
             token: "MTA...",
             owner: "acme",
             identities: {MyApp.ChatMembers, []}}
        ]

  The bot connects to Discord's gateway, so it needs no public address. See
  `WardrikDiscord.Gateway`. With `:signing_secret`, the bot takes its events from a relay over
  HTTP instead. See `WardrikDiscord.Relay`.

  ## Options

  Takes `Wardrik.Chat`'s options, with the bot's token as `:token`, and these:

  #{NimbleOptions.docs(@schema)}

  ## Where agents answer

    * In a server's channels: the first time someone mentions the bot in a channel, the channel is
      bound to an agent. See `WardrikDiscord.Rooms`.
    * In threads: each conversation has a thread of its own, started from the message that began
      it.
    * In direct messages to the bot: the agent the channel's `:agents` names answers. A member's
      direct messages are one conversation.

  Discord names every channel and thread with an ID unique across servers, so the channel has a
  single workspace, `#{inspect("app")}`, for every server the bot is in.

  ## In the thread

    * While an agent works, the thread shows each step it takes in one message, edited as the run
      goes on. See `WardrikDiscord.Progress`.
    * A reply longer than one Discord message is posted in several.
    * A reply offers the questions its run suggested as buttons. See `WardrikDiscord.NextSteps`.
    * Each reply has thumbs up and down buttons. A press is recorded as `wardrik.run.rated` in
      the conversation's log. See `WardrikDiscord.Feedback`.
    * A message the agent takes gets 👀, then ✅ once answered.
  """

  use Wardrik.Chat

  alias Wardrik.Chat.Channel
  alias Wardrik.Chat.Outbound
  alias Wardrik.Chat.Workspace
  alias WardrikDiscord.API
  alias WardrikDiscord.Components
  alias WardrikDiscord.Messages
  alias WardrikDiscord.NextSteps
  alias WardrikDiscord.Progress
  alias WardrikDiscord.Text
  alias WardrikDiscord.Threads

  @workspace "app"
  @permissions 1_024 + 2_048 + 64 + 65_536 + 131_072 + 34_359_738_368 + 274_877_906_944

  @doc """
  Returns the `NimbleOptions` schema of the options that `WardrikDiscord` takes beyond the options
  of `Wardrik.Chat`.
  """
  @spec schema() :: NimbleOptions.t()
  def schema, do: @schema

  @doc """
  Answers a request sent to the channel over HTTP. Only a relay sends one, to a channel with
  `:signing_secret`. See `WardrikDiscord.Relay`.
  """
  @impl Wardrik.Channel
  def request(request, opts) do
    __MODULE__
    |> Wardrik.Chat.channel(opts)
    |> WardrikDiscord.Relay.request(request)
  end

  @impl Wardrik.Chat
  def children(%Channel{options: options} = channel) do
    NimbleOptions.validate!(options, @schema)
    [{Task.Supervisor, name: tasks(channel)}, {receiver(options), channel}]
  end

  defp receiver(options) do
    if Keyword.get(options, :signing_secret),
      do: WardrikDiscord.Relay,
      else: WardrikDiscord.Gateway
  end

  @doc "Returns the channel's one workspace, in which every server the bot is in is reached."
  @spec workspace(Channel.t()) :: {:ok, Workspace.t()} | :error
  def workspace(channel), do: Wardrik.Chat.workspace(channel, @workspace)

  @doc "Returns the name of the task supervisor that handles what Discord sends the channel."
  @spec tasks(Channel.t()) :: atom()
  def tasks(%Channel{wardrik: wardrik, name: name}),
    do: Module.concat([wardrik, "Channels", name, "Tasks"])

  @doc """
  Checks the bot's token with Discord, and returns the link that adds the bot to a server.

      WardrikDiscord.check(token: "MTA...")
      #=> {:ok, "posts as @Helper; add it to a server at https://discord.com/oauth2/authorize?..."}

      WardrikDiscord.check(token: "wrong")
      #=> {:error, "Discord refused its token: 401: Unauthorized (0)"}
  """
  @spec check(keyword()) :: {:ok, String.t()} | {:error, String.t()}
  def check(opts) do
    req_options = [retry: false] ++ Keyword.get(opts, :req_options, [])
    args = [token: opts[:token] || "", req_options: req_options] ++ Keyword.take(opts, [:api_url])

    case API.request(:get, "/users/@me", args) do
      {:ok, %{"id" => id, "username" => name}} ->
        {:ok, "posts as @#{name}; add it to a server at #{invite_url(id)}"}

      {:error, why} ->
        {:error, "Discord refused its token: #{API.describe_error(why)}"}
    end
  end

  @doc """
  Returns the link that adds the bot with ID `bot` to a server, with the permissions it uses: to
  see channels, read their history, send messages, start and post in threads, react, and mention
  everyone for a notice that pings `@here`. It also adds the bot's slash commands.
  """
  @spec invite_url(String.t()) :: String.t()
  def invite_url(bot) do
    query =
      URI.encode_query(%{
        client_id: bot,
        scope: "bot applications.commands",
        permissions: @permissions
      })

    "https://discord.com/oauth2/authorize?" <> query
  end

  @doc "Says how the channel takes what Discord sends, for a check of the deployment's settings."
  @spec describe(keyword()) :: {:ok, String.t()}
  def describe(opts) do
    if Keyword.get(opts, :signing_secret),
      do: {:ok, "takes Discord's events from a relay over HTTP"},
      else: {:ok, "takes Discord's events over its gateway"}
  end

  @impl Wardrik.Chat
  def deliver(%Outbound{} = outbound, channel) do
    {:ok, workspace} = workspace(channel)

    if shown?(workspace, outbound),
      do: {:skip, "but its turn was in a Discord thread, which shows it"},
      else: post_status(workspace, outbound)
  end

  defp shown?(workspace, %Outbound{body: {:notice, notice}}),
    do: Workspace.thread?(workspace, notice.conversation)

  defp shown?(_workspace, _outbound), do: false

  defp post_status(workspace, %Outbound{body: {:progress, _steps}} = outbound),
    do: Progress.show(workspace, outbound)

  defp post_status(workspace, %Outbound{body: {:stopped, answering}} = outbound),
    do: Messages.mark_stopped(workspace, outbound, answering)

  defp post_status(workspace, %Outbound{body: {:reply, text, answering}} = outbound) do
    with :ok <- post_reply(workspace, outbound, text),
         do: Messages.mark_answered(workspace, outbound, answering)
  end

  defp post_status(workspace, %Outbound{body: {:waiting, calls}} = outbound) do
    heading = "Waiting for someone to #{WardrikDiscord.Waiting.describe_asks(calls)}."

    workspace
    |> WardrikDiscord.Waiting.messages(calls, heading: heading)
    |> post_all(workspace, outbound)
  end

  defp post_status(workspace, %Outbound{body: {:failed, reason}} = outbound) do
    content = Text.clip("⚠️ It stopped with an error: " <> Text.escape(reason), 2_000)
    post_all([%{content: content}], workspace, outbound)
  end

  defp post_status(workspace, %Outbound{body: {:notice, notice}, room: room}),
    do: WardrikDiscord.Notices.post(workspace, notice, room: room)

  defp post_status(workspace, %Outbound{body: {:said, said}} = outbound),
    do: post_all([%{content: "-# " <> Text.escape(said)}], workspace, outbound)

  defp post_status(workspace, %Outbound{body: {:surface, _id, messages}} = outbound) do
    case WardrikDiscord.Surfaces.build(messages) do
      {:ok, surface} -> show_surface(workspace, outbound, surface)
      :deleted -> delete_surface(workspace, outbound)
      :error -> {:skip, "its messages don't make a surface"}
    end
  end

  defp show_surface(workspace, outbound, surface) do
    place = %{agent: outbound.agent, conversation: outbound.conversation, room: outbound.room}
    dashboard = workspace.channel.dashboard
    shown = WardrikDiscord.Surfaces.message(workspace, surface, place, dashboard: dashboard)
    change_or_post(workspace, outbound, shown)
  end

  defp change_or_post(workspace, %Outbound{shown: nil} = outbound, message) do
    with {:ok, %{"id" => id}} <-
           Threads.post(workspace, message, room: outbound.room, thread: outbound.thread),
         do: {:ok, id}
  end

  defp change_or_post(workspace, %Outbound{shown: shown} = outbound, message) do
    place = Threads.locate(outbound.room, outbound.thread)

    case API.edit_message(workspace, place, shown, message) do
      {:ok, _edited} ->
        {:ok, shown}

      {:error, {:discord, 10_008, _message}} ->
        change_or_post(workspace, %{outbound | shown: nil}, message)

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp delete_surface(_workspace, %Outbound{shown: nil}), do: :ok

  defp delete_surface(workspace, %Outbound{shown: shown} = outbound) do
    place = Threads.locate(outbound.room, outbound.thread)

    case API.request_in(workspace, :delete, "/channels/#{place}/messages/#{shown}") do
      {:ok, _deleted} -> :ok
      {:error, {:discord, 10_008, _message}} -> :ok
      {:error, reason} -> {:error, reason}
    end
  end

  defp post_reply(workspace, outbound, text) do
    {first, [last]} =
      text
      |> fill_reply()
      |> Text.split()
      |> Enum.split(-1)

    rows = NextSteps.rows(workspace, outbound) ++ feedback(workspace, outbound)
    messages = Enum.map(first, &%{content: &1}) ++ [%{content: last, components: rows}]
    post_all(messages, workspace, outbound)
  end

  defp fill_reply(""), do: "*It answered nothing.*"
  defp fill_reply(text), do: text

  defp feedback(_workspace, %Outbound{run: nil}), do: []

  defp feedback(workspace, outbound) do
    buttons = WardrikDiscord.Feedback.buttons(workspace, outbound)
    [Components.row(buttons)]
  end

  defp post_all(messages, workspace, outbound) do
    Enum.reduce_while(messages, :ok, fn message, :ok ->
      case Threads.post(workspace, message, room: outbound.room, thread: outbound.thread) do
        {:ok, _posted} -> {:cont, :ok}
        {:error, reason} -> {:halt, {:error, reason}}
      end
    end)
  end
end

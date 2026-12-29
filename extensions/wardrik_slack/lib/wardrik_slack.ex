defmodule WardrikSlack do
  @schema NimbleOptions.new!(
            signing_secret: [
              type: {:or, [:string, nil]},
              doc: """
              Takes Slack's requests over HTTP, at `/v1/channels/{channel}/events` and
              `/v1/channels/{channel}/actions`. See `WardrikSlack.HTTP`.
              """
            ],
            app_token: [
              type: {:or, [:string, nil]},
              doc: """
              An app-level token, `xapp-...`, with `connections:write`. Takes Slack's requests over
              Socket Mode, with no public address. For testing. See `WardrikSlack.Socket`.
              """
            ],
            client_id: [
              type: {:or, [:string, nil]},
              doc:
                "Adds one app to many workspaces, with `:client_secret`. See `WardrikSlack.Install`."
            ],
            client_secret: [type: {:or, [:string, nil]}, doc: "The app's client secret."],
            redirect_uri: [
              type: :string,
              doc: "Where Slack sends someone once they've added the app."
            ],
            home: [
              type: {:or, [{:tuple, [:atom, :any]}, {:in, [false]}]},
              doc: """
              The module and options that fill the app's Home tab, or `false` to leave it alone.
              `{WardrikSlack.Home.Agents, []}` unless set. See `WardrikSlack.Home`.
              """
            ],
            req_options: [
              type: :keyword_list,
              default: [],
              doc: "Merged into every request to Slack."
            ]
          )

  # The moduledoc lists the options from the schema above.
  # credo:disable-for-next-line Credo.Check.Readability.StrictModuleLayout
  @moduledoc """
  Lets people talk to your agents in Slack. A person mentions the app in a channel or sends it a
  direct message, and the agent answers in a thread. When an agent needs approval for a call, it
  asks in the same conversation, with Approve and Deny buttons.

  The channel goes in the `:channels` option of your runtime. `:identities` names the module that
  says which user of your app a member is, so that your authorizer can check what they may do: see
  `Wardrik.Chat.Identities`. [Chat apps](https://hexdocs.pm/wardrik/chat.html) goes through the
  setup.

      config :my_app, MyApp.AgentRuntime,
        channels: [
          slack:
            {WardrikSlack,
             token: "xoxb-...",
             signing_secret: "...",
             owner: "acme",
             identities: {MyApp.ChatMembers, []}}
        ]

  ## Options

  Takes `Wardrik.Chat`'s options, with the bot token (`xoxb-...`) as `:token`, and these:

  #{NimbleOptions.docs(@schema)}

  ## In the thread

    * While an agent works, the thread shows each step it takes: each model call, with the end of
      its reasoning, each tool call and each retry. A step that runs quietly shows how long it has
      run. The reply follows it. See `WardrikSlack.Progress`.
    * A reply offers the next steps its run suggested: as the Messages tab's prompts in a direct
      message, or as buttons in a channel. See `WardrikSlack.NextSteps`.
    * Each reply has thumbs up and down buttons. A press is recorded as `wardrik.run.rated` in
      the conversation's log. See `WardrikSlack.Feedback`.
    * A message the agent takes gets :eyes:, then :white_check_mark: once answered.

  ## Home tab

  The app's Home tab shows the agents a member can use and the calls waiting for a decision,
  each with a link to its thread. See `WardrikSlack.Home` to show your own page.
  """

  use Wardrik.Chat

  alias Wardrik.Chat.Channel
  alias Wardrik.Chat.Install
  alias Wardrik.Chat.Outbound
  alias Wardrik.Chat.Workspace
  alias Wardrik.Reason
  alias WardrikSlack.API
  alias WardrikSlack.Blocks
  alias WardrikSlack.Messages
  alias WardrikSlack.NextSteps
  alias WardrikSlack.Progress

  @doc """
  Returns the `NimbleOptions` schema of the options that `WardrikSlack` takes beyond the options of
  `Wardrik.Chat`.
  """
  @spec schema() :: NimbleOptions.t()
  def schema, do: @schema

  @impl Wardrik.Channel
  def request(request, opts) do
    __MODULE__
    |> Wardrik.Chat.channel(opts)
    |> WardrikSlack.HTTP.request(request)
  end

  @impl Wardrik.Chat
  def children(%Channel{options: options} = channel) do
    NimbleOptions.validate!(options, @schema)

    socket =
      if Keyword.has_key?(options, :app_token), do: [{WardrikSlack.Socket, channel}], else: []

    [{Task.Supervisor, name: tasks(channel)} | socket]
  end

  @doc """
  Says how the channel takes Slack's events, for a check of the deployment's settings.

      WardrikSlack.describe(app_token: "xapp-...")
      #=> {:ok, "takes Slack's events over Socket Mode"}

  Returns an error when the channel has neither `:app_token` nor `:signing_secret`.
  """
  @spec describe(keyword()) :: {:ok, String.t()} | {:error, String.t()}
  def describe(opts) do
    cond do
      opts[:app_token] -> {:ok, "takes Slack's events over Socket Mode"}
      opts[:signing_secret] -> {:ok, "takes Slack's events over HTTP"}
      true -> {:error, "takes nothing from Slack; give it signing_secret or app_token"}
    end
  end

  @doc """
  Checks a channel's tokens with Slack.

      WardrikSlack.check(token: "xoxb-...", app_token: "xapp-...")
      #=> {:ok, "posts as @wardrik in Acme"}

      WardrikSlack.check(token: "xoxb-wrong")
      #=> {:error, "Slack refused its token: \"invalid_auth\""}

  Without `:token`, the per-workspace tokens aren't checked.
  """
  @spec check(keyword()) :: {:ok, String.t()} | {:error, String.t()}
  def check(opts) do
    req_options = [retry: false] ++ Keyword.get(opts, :req_options, [])

    with {:ok, said} <- bot(opts[:token], req_options),
         :ok <- app(opts[:app_token], req_options),
         do: {:ok, said}
  end

  defp bot(nil, _req_options), do: {:ok, "keeps a token for each workspace it's added to"}

  defp bot(token, req_options) do
    case API.post("auth.test", token: token, body: %{}, req_options: req_options) do
      {:ok, %{"user" => user, "team" => team}} -> {:ok, "posts as @#{user} in #{team}"}
      {:error, why} -> {:error, "Slack refused its token: #{Reason.message(why)}"}
    end
  end

  defp app(nil, _req_options), do: :ok

  defp app(token, req_options) do
    case API.post("apps.connections.open", token: token, body: %{}, req_options: req_options) do
      {:ok, _url} -> :ok
      {:error, why} -> {:error, "Slack refused its app_token: #{Reason.message(why)}"}
    end
  end

  @doc "Returns the name of the task supervisor that handles what Slack sends the channel."
  @spec tasks(Channel.t()) :: atom()
  def tasks(%Channel{wardrik: wardrik, name: name}),
    do: Module.concat([wardrik, "Channels", name, "Tasks"])

  @doc "Returns the URL where someone acting for `owner` adds the app. See `WardrikSlack.Install.url/3`."
  @impl Wardrik.Chat
  def install_url(%Install{owner: owner, return_to: return_to}, channel),
    do: WardrikSlack.Install.url(channel, owner, return_to: return_to)

  @doc "Adds the app to a workspace once Slack sends someone back. See `WardrikSlack.Install.complete_install/3`."
  @impl Wardrik.Chat
  def complete_install(%Install{owner: owner, query: query}, channel),
    do: WardrikSlack.Install.complete_install(channel, owner, query)

  @doc """
  Uninstalls the app from `workspace` and forgets the workspace.

  The workspace is forgotten even if Slack refuses. Slack confirms with an `app_uninstalled` event.
  """
  @impl Wardrik.Chat
  def uninstall(workspace, channel) do
    with {:ok, installation} <- Channel.installation(channel, workspace) do
      credentials = %{
        client_id: channel.options[:client_id],
        client_secret: channel.options[:client_secret]
      }

      _asked =
        API.read("apps.uninstall",
          token: installation.token,
          params: credentials,
          req_options: API.req_options(channel)
        )
    end

    Channel.uninstall(channel, workspace)
  end

  @impl Wardrik.Chat
  def deliver(%Outbound{installation: installation} = outbound, channel) do
    workspace = %Workspace{channel: channel, installation: installation}

    if shown?(workspace, outbound),
      do: {:skip, "but its turn was in a Slack thread, which shows it"},
      else: post_status(workspace, outbound)
  end

  # A turn in one of the workspace's threads is answered there; its notice would repeat it.
  defp shown?(workspace, %Outbound{body: {:notice, notice}}),
    do: Workspace.thread?(workspace, notice.conversation)

  defp shown?(_workspace, _outbound), do: false

  defp post_status(workspace, %Outbound{body: {:progress, _steps}} = outbound),
    do: Progress.show(workspace, outbound)

  defp post_status(workspace, %Outbound{room: room, body: {:stopped, answering}} = outbound) do
    :ok = Progress.finish(workspace, outbound)
    Messages.mark_stopped(workspace, room, answering)
  end

  defp post_status(workspace, %Outbound{room: room, body: {:reply, text, answering}} = outbound) do
    :ok = Progress.finish(workspace, outbound)

    with :ok <- post_message(workspace, outbound, reply(outbound, text)) do
      :ok = NextSteps.suggest(workspace, outbound)
      Messages.mark_answered(workspace, room, answering)
    end
  end

  defp post_status(workspace, %Outbound{body: {:waiting, calls}} = outbound) do
    :ok = Progress.finish(workspace, outbound)
    post_message(workspace, outbound, WardrikSlack.Waiting.message(calls))
  end

  defp post_status(workspace, %Outbound{body: {:failed, reason}} = outbound) do
    :ok = Progress.finish(workspace, outbound)
    text = ":warning: It stopped with an error: " <> Blocks.escape(reason)
    post_message(workspace, outbound, %{text: text})
  end

  # Records the notice's thread, so replies to the notice go to the notice's agent.
  defp post_status(workspace, %Outbound{body: {:notice, notice}} = outbound) do
    with {:ok, %{"channel" => room, "ts" => ts}} <-
           message(workspace, outbound, WardrikSlack.Notices.message(notice)),
         do: Wardrik.Chat.Rooms.start(workspace, room: room, thread: ts, notice: notice)
  end

  defp post_status(workspace, %Outbound{body: {:surface, _id, messages}} = outbound) do
    case WardrikSlack.Surfaces.build(messages) do
      {:ok, surface} -> show_surface(workspace, outbound, surface)
      :deleted -> delete_surface(workspace, outbound)
      :error -> {:skip, "its messages don't make a surface"}
    end
  end

  defp post_status(workspace, %Outbound{body: {:said, said}} = outbound) do
    text = Blocks.escape(said)
    post_message(workspace, outbound, %{text: text, blocks: [Blocks.context(text)]})
  end

  defp show_surface(workspace, outbound, surface) do
    shown =
      WardrikSlack.Surfaces.message(surface,
        agent: outbound.agent,
        conversation: outbound.conversation,
        dashboard: workspace.channel.dashboard
      )

    with {:ok, %{"ts" => ts}} <- change_or_post(workspace, outbound, shown), do: {:ok, ts}
  end

  defp change_or_post(workspace, %Outbound{shown: nil} = outbound, message),
    do: message(workspace, outbound, message)

  defp change_or_post(workspace, %Outbound{room: room, shown: shown} = outbound, message) do
    changed = Map.merge(message, %{channel: room, ts: shown})

    case API.post_in(workspace, "chat.update", changed) do
      {:error, "message_not_found"} -> message(workspace, outbound, message)
      result -> result
    end
  end

  defp delete_surface(_workspace, %Outbound{shown: nil}), do: :ok

  defp delete_surface(workspace, %Outbound{room: room, shown: shown}) do
    with {:ok, _deleted} <- API.post_in(workspace, "chat.delete", %{channel: room, ts: shown}),
         do: :ok
  end

  defp post_message(workspace, outbound, message) do
    with {:ok, _posted} <- message(workspace, outbound, message), do: :ok
  end

  defp reply(outbound, ""), do: reply(outbound, "_It answered nothing._")

  defp reply(outbound, text),
    do: %{
      text: Blocks.escape_clip(text, 3_000),
      blocks: [Blocks.markdown(text)] ++ NextSteps.blocks(outbound) ++ feedback(outbound)
    }

  # A reply carries its run, except one whose run the room's saved state no longer holds.
  defp feedback(%Outbound{run: nil}), do: []
  defp feedback(outbound), do: [WardrikSlack.Feedback.block(outbound)]

  defp message(workspace, %Outbound{room: room, thread: nil}, message),
    do: API.post_in(workspace, "chat.postMessage", Map.put(message, :channel, room))

  defp message(workspace, %Outbound{room: room, thread: thread}, message),
    do:
      API.post_in(
        workspace,
        "chat.postMessage",
        Map.merge(message, %{channel: room, thread_ts: thread})
      )
end

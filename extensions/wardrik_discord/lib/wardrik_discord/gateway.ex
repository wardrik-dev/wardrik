defmodule WardrikDiscord.Gateway do
  @moduledoc """
  Keeps the bot connected to Discord's gateway, which sends it messages and button presses.

    * One node in a cluster connects. Discord sends every event to each connection, so two
      connections would answer each message twice. The other nodes wait, and one of them connects
      if the node that connected stops.
    * Resumes a dropped session, so Discord sends the events it missed. Identifies again when
      Discord won't resume.
    * Connects again with backoff, up to a minute apart. Stops trying when Discord refuses the
      token or the intents, and logs what to change.
    * Keeps the parent channel of each thread it hears of, so a message in a thread reaches the
      thread's conversation.
    * Handles each message and button press in a task of its own.
  """

  use GenServer

  alias Wardrik.Chat.Channel
  alias WardrikDiscord.API
  alias WardrikDiscord.Dispatch
  alias WardrikDiscord.Gateway.Connection
  alias WardrikDiscord.Gateway.Frame
  alias WardrikDiscord.Gateway.Session

  require Logger

  @first_backoff 1_000
  @max_backoff 60_000
  @threads [10, 11, 12]
  @guilds 1
  @guild_messages 512
  @direct_messages 4_096
  @message_content 32_768

  @doc "Starts the gateway for `channel`."
  @spec start_link(Channel.t()) :: GenServer.on_start()
  def start_link(%Channel{} = channel), do: GenServer.start_link(__MODULE__, channel)

  @doc """
  Returns the gateway intents the channel asks for: servers, their messages and direct messages,
  and the text of messages unless `:message_content` is `false`.
  """
  @spec intents(Channel.t()) :: non_neg_integer()
  def intents(%Channel{options: options}) do
    content = if Keyword.get(options, :message_content, true), do: @message_content, else: 0
    @guilds + @guild_messages + @direct_messages + content
  end

  @impl GenServer
  def init(channel) do
    Process.flag(:trap_exit, true)

    state = %{
      channel: channel,
      connection: nil,
      backoff: @first_backoff,
      session: nil,
      bot: nil,
      parents: %{}
    }

    {:ok, state, {:continue, :claim}}
  end

  @impl GenServer
  def handle_continue(:claim, state), do: claim(state)

  @impl GenServer
  def handle_info(:claim, state), do: claim(state)
  def handle_info(:connect, state), do: connect(state)
  def handle_info({:DOWN, _ref, :process, _holder, _reason}, state), do: claim(state)

  def handle_info({:dispatch, type, data, sequence}, state) do
    state
    |> put_sequence(sequence)
    |> handle_dispatch(type, data)
  end

  def handle_info(:invalid_session, state), do: {:noreply, %{state | session: nil}}

  def handle_info({:EXIT, connection, reason}, %{connection: connection} = state),
    do: handle_closed(%{state | connection: nil}, reason)

  def handle_info(_message, state), do: {:noreply, state}

  defp claim(%{channel: channel} = state) do
    name = {__MODULE__, channel.wardrik, channel.name}

    case :global.register_name(name, self()) do
      :yes -> connect(state)
      :no -> wait_for(state, :global.whereis_name(name))
    end
  end

  defp wait_for(state, :undefined) do
    Process.send_after(self(), :claim, @first_backoff)
    {:noreply, state}
  end

  defp wait_for(state, holder) do
    Process.monitor(holder)
    {:noreply, state}
  end

  defp connect(%{channel: channel} = state) do
    {:ok, workspace} = WardrikDiscord.workspace(channel)
    token = workspace.installation.token

    # This process supervises the connection: it traps the exit, and connects again.
    # credo:disable-for-lines:10 Wardrik.Credo.Check.SupervisedProcesses
    with {:ok, url} <- find_url(workspace, state.session),
         {:ok, connection} <-
           Connection.start_link(url,
             owner: self(),
             token: token,
             intents: intents(channel),
             session: state.session
           ) do
      {:noreply, %{state | connection: connection}}
    else
      {:error, reason} ->
        Logger.warning("Discord's gateway didn't connect: #{describe(reason)}")
        retry(state)
    end
  end

  defp find_url(_workspace, %Session{url: url}), do: {:ok, Frame.url(url)}

  defp find_url(workspace, nil) do
    with {:ok, %{"url" => url}} <- API.request_in(workspace, :get, "/gateway/bot"),
         do: {:ok, Frame.url(url)}
  end

  defp describe(%{__exception__: true} = error), do: Exception.message(error)
  defp describe({:discord, _code, _message} = error), do: API.describe_error(error)
  defp describe({:status, _status} = error), do: API.describe_error(error)
  defp describe(reason), do: inspect(reason)

  defp handle_closed(state, reason) do
    if Frame.fatal?(reason) do
      Logger.error("Discord closed the gateway for good: #{explain_close(reason)}")
      {:noreply, state}
    else
      retry(state)
    end
  end

  defp explain_close({:remote, 4004, _message}),
    do: "it refused the bot's token. Give the channel the token from the Bot page of the app."

  defp explain_close({:remote, 4014, _message}),
    do:
      "the app may not read message text. Turn on Message Content Intent on the Bot page of " <>
        "the app, or set message_content: false."

  defp explain_close({:remote, code, message}), do: "#{message} (#{code})"

  defp retry(state) do
    Process.send_after(self(), :connect, state.backoff)
    {:noreply, %{state | backoff: min(state.backoff * 2, @max_backoff)}}
  end

  defp put_sequence(%{session: %Session{} = session} = state, sequence),
    do: %{state | session: %{session | sequence: sequence}}

  defp put_sequence(state, _sequence), do: state

  defp handle_dispatch(state, "READY", data) do
    session = %Session{id: data["session_id"], url: data["resume_gateway_url"]}
    bot = get_in(data, ["user", "id"])
    application = get_in(data, ["application", "id"]) || bot
    state = %{state | session: session, bot: bot, backoff: @first_backoff}
    run(state, fn -> Dispatch.ready(state.channel, application) end)
  end

  defp handle_dispatch(state, "RESUMED", _data),
    do: {:noreply, %{state | backoff: @first_backoff}}

  defp handle_dispatch(state, "GUILD_CREATE", data) do
    places = Map.get(data, "channels", []) ++ Map.get(data, "threads", [])
    state = put_parents(state, places)
    run(state, fn -> Dispatch.guild(state.channel, data) end)
  end

  defp handle_dispatch(state, "THREAD_LIST_SYNC", data),
    do: {:noreply, put_parents(state, Map.get(data, "threads", []))}

  defp handle_dispatch(state, type, data)
       when type in ["THREAD_CREATE", "THREAD_UPDATE", "CHANNEL_CREATE"],
       do: {:noreply, put_parents(state, [data])}

  defp handle_dispatch(state, "MESSAGE_CREATE", data) do
    parent = Map.fetch(state.parents, data["channel_id"])
    run(state, fn -> Dispatch.message(state.channel, data, bot: state.bot, parent: parent) end)
  end

  defp handle_dispatch(state, "INTERACTION_CREATE", data),
    do: run(state, fn -> Dispatch.interaction(state.channel, data, bot: state.bot) end)

  defp handle_dispatch(state, _type, _data), do: {:noreply, state}

  defp put_parents(state, places) do
    parents = Map.new(places, &read_parent/1)
    %{state | parents: Map.merge(state.parents, parents)}
  end

  defp read_parent(%{"id" => id, "type" => type, "parent_id" => parent}) when type in @threads,
    do: {id, parent}

  defp read_parent(%{"id" => id}), do: {id, nil}

  defp run(state, work) do
    tasks = WardrikDiscord.tasks(state.channel)
    {:ok, _pid} = Task.Supervisor.start_child(tasks, work)
    {:noreply, state}
  end
end

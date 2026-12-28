defmodule WardrikDiscord.Relay do
  @moduledoc """
  Takes Discord's events from a relay over HTTP, in place of the gateway, when the channel has
  `:signing_secret`.

  A relay holds the one gateway connection of a bot that many deployments share, and sends each
  deployment the events of its own servers. It posts each event to `/v1/channels/{channel}/events`
  unchanged from the gateway, in the form `{"t": type, "d": data}`. Each post carries a
  [Standard Webhooks](https://www.standardwebhooks.com/) signature made with the channel's signing
  secret.

    * A request that isn't signed, or that was signed over five minutes ago, gets `401`.
    * Each event gets `202` at once. `WardrikDiscord.Events` routes it, and its work runs in a
      task of its own.
    * The first time the relay sends an event from a server, the bot registers its slash commands
      in that server, if they changed. See `WardrikDiscord.Commands.register_in/3`.
    * The bot learns its own user ID from Discord's API, at `:api_url`, which the relay serves too.
  """

  use GenServer

  alias Wardrik.Chat.Channel
  alias Wardrik.Triggers.Webhook
  alias WardrikDiscord.API
  alias WardrikDiscord.Commands
  alias WardrikDiscord.Events

  require Logger

  @retry 30_000

  @doc "Starts the relay's receiver for `channel`."
  @spec start_link(Channel.t()) :: GenServer.on_start()
  def start_link(%Channel{} = channel),
    do: GenServer.start_link(__MODULE__, channel, name: name(channel))

  @doc "Answers a `request` that a relay sent `channel`."
  @spec request(Channel.t(), Wardrik.Channel.request()) :: Wardrik.Channel.response()
  def request(%Channel{options: options} = channel, request) do
    options
    |> Keyword.get(:signing_secret)
    |> serve(channel, request)
  end

  defp serve(nil, _channel, _request),
    do: text(404, "This channel takes Discord's events over its gateway.")

  defp serve(secret, channel, %{path: "events"} = request) do
    now = DateTime.utc_now()
    signed = Map.take(request, [:body, :headers])

    case Webhook.verify(signed, verify: :standard, secret: secret, now: now) do
      :ok -> take(channel, request.body)
      {:error, _why} -> text(401, "The relay didn't sign this.")
    end
  end

  defp serve(_secret, _channel, _request), do: text(404, "A relay sends nothing here.")

  defp take(channel, body) do
    case JSON.decode(body) do
      {:ok, %{"t" => type, "d" => %{} = data}} ->
        channel
        |> name()
        |> GenServer.cast({:event, type, data})

        text(202, "")

      _unreadable ->
        text(400, "That isn't an event the gateway sends.")
    end
  end

  defp text(status, body),
    do: %{status: status, headers: %{"content-type" => "text/plain"}, body: body}

  @impl GenServer
  def init(channel),
    do: {:ok, %{events: Events.new(channel), guilds: MapSet.new()}, {:continue, :identify}}

  @impl GenServer
  def handle_continue(:identify, state), do: {:noreply, identify(state)}

  @impl GenServer
  def handle_info(:identify, state), do: {:noreply, identify(state)}

  @impl GenServer
  def handle_cast({:event, type, data}, state) do
    state = identify(state)
    {events, work} = Events.handle(state.events, type, data)
    run(events.channel, work)

    state = %{state | events: events}

    data
    |> read_guild(type)
    |> register_commands(state)
    |> then(&{:noreply, &1})
  end

  defp identify(%{events: %Events{bot: nil, channel: channel} = events} = state) do
    {:ok, workspace} = WardrikDiscord.workspace(channel)

    case API.request_in(workspace, :get, "/users/@me") do
      {:ok, %{"id" => bot}} ->
        %{state | events: %{events | bot: bot}}

      {:error, reason} ->
        Logger.warning("Discord's API didn't say who the bot is: #{API.describe_error(reason)}")
        Process.send_after(self(), :identify, @retry)
        state
    end
  end

  defp identify(state), do: state

  defp read_guild(%{"id" => guild}, "GUILD_CREATE"), do: guild
  defp read_guild(data, _type), do: data["guild_id"]

  defp register_commands(nil, state), do: state

  defp register_commands(guild, %{events: %Events{bot: bot, channel: channel}} = state)
       when is_binary(bot) do
    if MapSet.member?(state.guilds, guild) do
      state
    else
      {:ok, workspace} = WardrikDiscord.workspace(channel)
      run(channel, fn -> Commands.register_in(workspace, bot, guild) end)
      %{state | guilds: MapSet.put(state.guilds, guild)}
    end
  end

  defp register_commands(_guild, state), do: state

  defp run(_channel, nil), do: :ok

  defp run(channel, work) do
    tasks = WardrikDiscord.tasks(channel)
    {:ok, _pid} = Task.Supervisor.start_child(tasks, work)
    :ok
  end

  defp name(%Channel{wardrik: wardrik, name: name}),
    do: Module.concat([wardrik, "Channels", name, "Relay"])
end

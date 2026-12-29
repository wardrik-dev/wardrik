defmodule WardrikTelegram.Relay do
  @moduledoc """
  Takes Telegram's updates from a relay over HTTP, in place of `WardrikTelegram.Poller`, when the
  channel has `:signing_secret`.

  A relay takes the updates of a bot that many deployments share, and sends each deployment the
  updates of its own chats. It posts each update to `/v1/channels/{channel}/events`, unchanged from
  Telegram. Each post carries a [Standard Webhooks](https://www.standardwebhooks.com/) signature
  made with the channel's signing secret.

    * A request that isn't signed, or that was signed over five minutes ago, gets `401`.
    * Each update gets `202` at once, and is handled in a task of its own.
    * The bot learns who it is from Telegram's API, at `:api_url`, which the relay serves too. An
      update that comes before it knows is tried again every five seconds.
  """

  use GenServer

  alias Wardrik.Chat.Channel
  alias Wardrik.Triggers.Webhook
  alias WardrikTelegram.API
  alias WardrikTelegram.Bot
  alias WardrikTelegram.Dispatch

  require Logger

  @retry 5_000
  @refused [401, 404]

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
    do: text(404, "This channel asks Telegram for its updates.")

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
      {:ok, %{"update_id" => _id} = update} ->
        channel
        |> name()
        |> GenServer.cast({:update, update})

        text(202, "")

      _unreadable ->
        text(400, "That isn't an update that Telegram sends.")
    end
  end

  defp text(status, body),
    do: %{status: status, headers: %{"content-type" => "text/plain"}, body: body}

  @impl GenServer
  def init(channel), do: {:ok, channel, {:continue, :identify}}

  @impl GenServer
  def handle_continue(:identify, channel),
    do: {:noreply, %{channel: channel, bot: fetch_bot(channel)}}

  @impl GenServer
  def handle_cast({:update, update}, state), do: pass(state, update)

  @impl GenServer
  def handle_info({:update, update}, state),
    do: pass(%{state | bot: fetch_bot(state.channel)}, update)

  defp fetch_bot(channel) do
    {:ok, workspace} = WardrikTelegram.workspace(channel)
    Bot.fetch(workspace)
  end

  defp pass(%{channel: channel, bot: {:ok, bot}} = state, update) do
    :ok = Dispatch.run(channel, update, bot)
    {:noreply, state}
  end

  defp pass(%{bot: {:error, {:telegram, code, _why} = reason}} = state, _update)
       when code in @refused do
    Logger.error("Telegram's API refused the channel's token: #{API.describe_error(reason)}")
    {:noreply, state}
  end

  defp pass(%{bot: {:error, reason}} = state, update) do
    Logger.warning("Telegram's API didn't say who the bot is: #{API.describe_error(reason)}")
    Process.send_after(self(), {:update, update}, @retry)
    {:noreply, state}
  end

  defp name(%Channel{wardrik: wardrik, name: name}),
    do: Module.concat([wardrik, "Channels", name, "Relay"])
end

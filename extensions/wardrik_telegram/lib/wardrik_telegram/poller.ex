defmodule WardrikTelegram.Poller do
  @moduledoc """
  Asks Telegram for the bot's updates, so the bot needs no public address.

    * Each request waits up to 50 seconds for an update, and Telegram answers as soon as one comes.
    * One node in a cluster asks. Telegram refuses a second request for the same bot. The other
      nodes wait, and one of them takes over if the node that asks stops.
    * Telegram keeps updates for 24 hours, so the bot answers what came while it was away.
    * Asks again with backoff after a failure, up to a minute apart. Stops when Telegram refuses the
      token, and logs what to change.
  """

  use GenServer

  alias Wardrik.Chat.Channel
  alias WardrikTelegram.API
  alias WardrikTelegram.Bot
  alias WardrikTelegram.Commands
  alias WardrikTelegram.Dispatch

  require Logger

  @first_backoff 1_000
  @max_backoff 60_000
  @wait_seconds 50
  @receive_timeout 60_000
  @refused [401, 404]

  @doc "Starts the poller for `channel`."
  @spec start_link(Channel.t()) :: GenServer.on_start()
  def start_link(%Channel{} = channel), do: GenServer.start_link(__MODULE__, channel)

  @impl GenServer
  def init(channel), do: {:ok, %{channel: channel, backoff: @first_backoff}, {:continue, :claim}}

  @impl GenServer
  def handle_continue(:claim, state), do: claim(state)

  @impl GenServer
  def handle_info(:claim, state), do: claim(state)
  def handle_info(:connect, state), do: connect(state)
  def handle_info({:poll, bot, offset}, state), do: poll(state, bot, offset)
  def handle_info({:DOWN, _ref, :process, _holder, _reason}, state), do: claim(state)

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

  defp connect(state) do
    {:ok, workspace} = WardrikTelegram.workspace(state.channel)

    with {:ok, bot} <- Bot.fetch(workspace),
         :ok <- Commands.register(workspace) do
      send(self(), {:poll, bot, 0})
      {:noreply, state}
    else
      {:error, reason} -> handle_failure(state, reason, :connect)
    end
  end

  defp poll(state, bot, offset) do
    {:ok, workspace} = WardrikTelegram.workspace(state.channel)
    params = %{offset: offset, timeout: @wait_seconds, allowed_updates: Dispatch.kinds()}
    options = [retry: false, receive_timeout: @receive_timeout]

    case API.request_in(workspace, "getUpdates", params, options) do
      {:ok, updates} ->
        Enum.each(updates, &Dispatch.run(state.channel, &1, bot))
        send(self(), {:poll, bot, find_next(updates, offset)})
        {:noreply, %{state | backoff: @first_backoff}}

      {:error, reason} ->
        handle_failure(state, reason, {:poll, bot, offset})
    end
  end

  defp find_next(updates, offset) do
    updates
    |> Enum.map(&(&1["update_id"] + 1))
    |> Enum.max(fn -> offset end)
  end

  defp handle_failure(state, {:telegram, code, _why}, _next) when code in @refused do
    Logger.error(
      "Telegram refused the bot's token, so the bot is off. Give the channel the token that " <>
        "@BotFather shows for the bot."
    )

    {:noreply, state}
  end

  defp handle_failure(state, reason, next) do
    Logger.warning("Telegram sent the bot no updates: #{API.describe_error(reason)}")
    Process.send_after(self(), next, state.backoff)
    {:noreply, %{state | backoff: min(state.backoff * 2, @max_backoff)}}
  end
end

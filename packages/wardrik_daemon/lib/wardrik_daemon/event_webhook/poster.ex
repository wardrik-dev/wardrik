defmodule WardrikDaemon.EventWebhook.Poster do
  @moduledoc """
  Holds the events that wait for `WardrikDaemon.EventWebhook`'s URL, and posts them one batch at a
  time. Each request runs in a task under `:tasks`, so events keep arriving while one is retried.
  """

  use GenServer

  alias Wardrik.Notify.Webhook
  alias WardrikCore.Retry

  require Logger

  @batch 100
  @waiting 10_000
  @wait_ms 1_000
  @retries [attempts: 6, max_wait: 60_000]

  @doc """
  Starts it with `:name`, the `Task.Supervisor` `:tasks`, the webhook's `:url`, and `:read_secret`, a
  function that returns `{:ok, secret}` for each request, or `{:error, reason}`.
  """
  @spec start_link(keyword()) :: GenServer.on_start()
  def start_link(opts), do: GenServer.start_link(__MODULE__, opts, name: opts[:name])

  @impl GenServer
  def init(opts) do
    webhook = %{url: opts[:url], read_secret: opts[:read_secret]}

    state = %{
      webhook: webhook,
      tasks: opts[:tasks],
      events: :queue.new(),
      dropped: 0,
      status: :idle
    }

    {:ok, state}
  end

  @impl GenServer
  def handle_cast({:event, event}, state) do
    state =
      state
      |> keep(event)
      |> schedule(@wait_ms)

    {:noreply, state}
  end

  @impl GenServer
  def handle_info(:post, state) do
    log_dropped(state.dropped)
    {batch, rest} = take_batch(state.events)
    events = :queue.to_list(batch)

    Task.Supervisor.async_nolink(state.tasks, fn -> post(state.webhook, events) end)
    {:noreply, %{state | events: rest, dropped: 0, status: :posting}}
  end

  def handle_info({ref, :ok}, state) do
    Process.demonitor(ref, [:flush])
    state = post_waiting(state)
    {:noreply, state}
  end

  def handle_info({:DOWN, _ref, :process, _task, reason}, state) do
    Logger.error("Posting events to #{state.webhook.url} crashed: #{inspect(reason)}")
    state = post_waiting(state)
    {:noreply, state}
  end

  defp take_batch(events) do
    size =
      events
      |> :queue.len()
      |> min(@batch)

    :queue.split(size, events)
  end

  defp keep(state, event) do
    events = :queue.in(event, state.events)

    if :queue.len(events) > @waiting,
      do: %{state | events: :queue.drop(events), dropped: state.dropped + 1},
      else: %{state | events: events}
  end

  defp schedule(%{status: :idle} = state, wait) do
    Process.send_after(self(), :post, wait)
    %{state | status: :scheduled}
  end

  defp schedule(state, _wait), do: state

  defp post_waiting(state) do
    idle = %{state | status: :idle}
    if :queue.is_empty(state.events), do: idle, else: schedule(idle, 0)
  end

  defp log_dropped(0), do: :ok

  defp log_dropped(dropped),
    do: Logger.warning("Dropped #{dropped} events, because more than #{@waiting} were waiting.")

  defp post(webhook, events) do
    body =
      events
      |> Enum.map(&Wardrik.Type.json/1)
      |> JSON.encode!()

    case Retry.run(@retries, fn -> request(webhook, body) end,
           transient: &failure/1,
           announce: &log_retry(webhook, &1)
         ) do
      {:ok, :ok} ->
        :ok

      {:spent, {:error, reason}, _tries} ->
        Logger.error(
          "Dropped #{length(events)} events that couldn't be posted to #{webhook.url}: #{reason}"
        )
    end
  end

  defp request(webhook, body) do
    with {:ok, secret} <- webhook.read_secret.() do
      signature = Webhook.sign(secret, body)
      send_signed(webhook, {body, signature})
    end
  end

  defp send_signed(webhook, {body, signature}) do
    case Req.post(webhook.url,
           body: body,
           headers: [
             {"content-type", "application/cloudevents-batch+json"},
             {"x-wardrik-signature", signature}
           ],
           retry: false,
           receive_timeout: 10_000
         ) do
      {:ok, %Req.Response{status: status}} when status in 200..299 -> :ok
      {:ok, %Req.Response{status: status}} -> {:error, "it answered #{status}"}
      {:error, error} -> {:error, Exception.message(error)}
    end
  end

  defp failure(:ok), do: nil
  defp failure({:error, reason}), do: reason

  defp log_retry(webhook, %{reason: reason}),
    do: Logger.warning("Couldn't post events to #{webhook.url}: #{reason}. Trying again.")
end

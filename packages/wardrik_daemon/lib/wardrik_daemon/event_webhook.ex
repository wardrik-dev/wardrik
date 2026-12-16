defmodule WardrikDaemon.EventWebhook do
  @types Enum.reject(WardrikProtocol.types(), &WardrikProtocol.live?/1)

  @options [
    url: [type: :string, required: true, doc: "Where to post."],
    secret: [
      type: :string,
      required: true,
      doc: "Signs the body in `x-wardrik-signature`. See `Wardrik.Notify.Webhook.sign/2`."
    ],
    types: [
      type: {:list, {:in, @types}},
      type_doc: "list of event types, such as `wardrik.run.completed`",
      default: @types,
      doc: "The events to send. Every stored event unless set."
    ]
  ]

  # The moduledoc lists the options from the schema above.
  # credo:disable-for-next-line Credo.Check.Readability.StrictModuleLayout
  @moduledoc """
  Posts the events of every agent, and the changes the audit records, to a URL. `config.yaml`'s
  `events` sets it:

      events:
        url: https://example.com/wardrik/events
        secret: "${EVENTS_SECRET}"
        types: [wardrik.run.completed, wardrik.run.interrupted]

    * The body is a JSON array of up to 100 CloudEvents, as `application/cloudevents-batch+json`.
    * Events are posted within about a second of when they happen.
    * Each node posts the events of the agents it runs, one request at a time. An agent's events
      stay in order.
    * Any status but 2xx is a failure. A failed request is retried up to 6 times within about a
      minute, and then its events are dropped. The log says how many.
    * A request that failed may still have arrived, so an event can come twice. Its `id` stays the
      same.
    * While a request is retried, up to 10,000 events wait for it. Past that, the oldest are
      dropped.
    * Events that wait when the daemon stops aren't posted. `GET /v1/events` still returns them.

  ## Options

  #{NimbleOptions.docs(@options)}
  """

  @behaviour Wardrik.Sink

  use GenServer

  alias Wardrik.Notify.Webhook
  alias WardrikCore.Retry

  require Logger

  @batch 100
  @waiting 10_000
  @wait_ms 1_000
  @retries [attempts: 6, max_wait: 60_000]

  @doc "Returns the options' schema."
  @spec schema() :: keyword()
  def schema, do: @options

  @doc "Starts it with the options above, and `:name`."
  @spec start_link(keyword()) :: GenServer.on_start()
  def start_link(opts), do: GenServer.start_link(__MODULE__, Map.new(opts), name: opts[:name])

  @impl Wardrik.Sink
  def handle_event(event, opts) do
    if event.type in opts[:types], do: GenServer.cast(opts[:name], {:event, event})
  end

  @impl GenServer
  def init(webhook) do
    {:ok, tasks} = Task.Supervisor.start_link()
    {:ok, %{webhook: webhook, tasks: tasks, events: :queue.new(), dropped: 0, status: :idle}}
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
    signature = Webhook.sign(webhook.secret, body)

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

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
    * Events that wait when the daemon stops, or when posting crashes, aren't posted. `GET /v1/events` still returns them.

  ## Options

  #{NimbleOptions.docs(@options)}
  """

  @behaviour Wardrik.Sink

  use Supervisor

  alias WardrikDaemon.EventWebhook.Poster

  @doc "Returns the options' schema."
  @spec schema() :: keyword()
  def schema, do: @options

  @doc "Starts it with the options above, and `:name`."
  @spec start_link(keyword()) :: Supervisor.on_start()
  def start_link(opts), do: Supervisor.start_link(__MODULE__, opts, name: opts[:name])

  @impl Wardrik.Sink
  def handle_event(event, opts) do
    poster = poster(opts[:name])
    if event.type in opts[:types], do: GenServer.cast(poster, {:event, event})
  end

  @impl Supervisor
  def init(opts) do
    name = opts[:name]
    tasks = Module.concat(name, "Tasks")
    poster = poster(name)

    children = [
      {Task.Supervisor, name: tasks},
      {Poster, name: poster, tasks: tasks, url: opts[:url], secret: opts[:secret]}
    ]

    Supervisor.init(children, strategy: :one_for_all)
  end

  defp poster(name), do: Module.concat(name, "Poster")
end

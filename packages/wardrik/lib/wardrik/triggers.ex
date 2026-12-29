defmodule Wardrik.Triggers do
  @moduledoc """
  Starts an agent's work when no person is there to ask: at a time, when a feed has a new entry, or
  when another service sends a webhook.

  It does for agents what a cron job or a webhook controller does in a web app. For example, one agent
  writes a report every morning at 9:00, and another sorts each new issue when GitHub sends a webhook.

  List the triggers in the agent's definition. Each one has a name, a time or an event, and the prompt
  that the agent gets:

      Wardrik.Agent.define(scope, "digest",
        model: "anthropic:claude-haiku-4-5",
        triggers: [%{name: "daily", every: "0 9 * * *", prompt: "Write today's update."}]
      )

  Nobody is signed in when a trigger runs, so the agent works for the user that your
  `Wardrik.Resolver` returns. [Triggers](triggers.md) sets up each kind of trigger. To run several
  agents in order on a schedule, use a `Wardrik.Workflow`.

  ## Notes

    * Triggers are kept in a `Wardrik.Store`. Each run happens once in the cluster.
    * Agents are asked through the `Wardrik.Triggers.Target` given as `:target`.
    * Trigger keys are in `Wardrik.Triggers.Trigger`.
    * A trigger can poll a `Wardrik.Triggers.Source` given as `:sources`, and asks the agent only
      when the source finds something new.

  ## With WardrikCore alone

  `Wardrik` does this for you. Do it yourself only to use this part with `WardrikCore` and without
  `Wardrik`:

      children = [
        {Wardrik.Triggers, name: MyApp.Triggers, store: store, target: {MyApp.Triggered, []}}
      ]

      :ok =
        Wardrik.Triggers.put(MyApp.Triggers, "agt_digest", [
          %{"name" => "daily", "every" => "0 9 * * *", "prompt" => "Write today's update."}
        ])
  """

  use Supervisor

  alias Wardrik.Triggers.Clock
  alias Wardrik.Triggers.Feed
  alias Wardrik.Triggers.Records
  alias Wardrik.Triggers.Run
  alias Wardrik.Triggers.Scheduler
  alias Wardrik.Triggers.Trigger

  @start_options NimbleOptions.new!(
                   name: [
                     type: :atom,
                     required: true,
                     doc: "The registered trigger supervisor name."
                   ],
                   store: [
                     type: :any,
                     required: true,
                     doc: "The Wardrik.Store used for trigger records."
                   ],
                   target: [
                     type: :mod_arg,
                     required: true,
                     doc: "The Wardrik.Triggers.Target callback module and options."
                   ],
                   handoff: [
                     type: {:or, [:mod_arg, nil]},
                     default: nil,
                     doc:
                       "A `{module, opts}` tuple for the `Wardrik.Triggers.Handoff` to ask before the agent."
                   ],
                   req_options: [
                     type: :keyword_list,
                     default: [],
                     doc: "Req options for feed requests."
                   ],
                   sources: [
                     type: {:list, :mod_arg},
                     default: [],
                     doc:
                       "More `Wardrik.Triggers.Source`s that triggers may poll, each as `{module, opts}`. The feed source is always included."
                   ],
                   reconcile: [
                     type: {:or, [:pos_integer, {:in, [:infinity]}]},
                     default: 60_000,
                     doc: "Milliseconds between trigger reconciliation runs."
                   ]
                 )

  @doc """
  Starts the triggers.

  ## Options

  #{NimbleOptions.docs(@start_options)}
  """
  @spec start_link(keyword()) :: Supervisor.on_start()
  def start_link(opts) do
    allowed =
      Enum.map(@start_options.schema, fn {key, settings} ->
        case Keyword.fetch(settings, :default) do
          {:ok, default} -> {key, default}
          :error -> key
        end
      end)

    opts = Keyword.validate!(opts, allowed)

    name = Keyword.fetch!(opts, :name)
    Supervisor.start_link(__MODULE__, Map.new(opts), name: name)
  end

  @doc """
  Replaces the triggers of `agent_id`.

      :ok =
        Wardrik.Triggers.put(MyApp.Triggers, "agt_digest", [
          %{"name" => "daily", "every" => "0 9 * * *", "prompt" => "Write today's update."}
        ])

    * A trigger whose `every` and `timezone` are unchanged keeps its next run.
    * A paused trigger stays paused.
    * An invalid trigger returns `{:error, message}` and changes nothing.
    * A failed store write returns `{:error, reason}` part way. Call `put/4` again to finish.

  ## Options

    * `:timezone` - the zone of each trigger without a `"timezone"` of its own, such as the
      agent's. Defaults to `"Etc/UTC"`.
  """
  @spec put(atom(), String.t(), [map()], timezone: String.t()) ::
          :ok | {:error, String.t() | term()}
  def put(triggers, agent_id, fields, opts \\ []) do
    with {:ok, decoded} <- decode_all(triggers, fields, opts),
         :ok <- set_all(triggers, agent_id, decoded),
         do: remove_others(triggers, agent_id, Enum.map(decoded, & &1.name))
  end

  @doc """
  Adds or replaces one trigger of `agent_id`, by its name.

      {:ok, trigger} =
        Wardrik.Triggers.set(MyApp.Triggers, "agt_digest", %{
          "every" => "@daily",
          "prompt" => "Hi"
        })

  An `at` that's past returns `{:error, message}`. `put/4` keeps one, and never runs it. Takes
  `put/4`'s options.
  """
  @spec set(atom(), String.t(), map(), timezone: String.t()) ::
          {:ok, Trigger.t()} | {:error, String.t() | term()}
  def set(triggers, agent_id, fields, opts \\ []) do
    with {:ok, trigger} <- decode_trigger(triggers, fields, opts),
         :ok <- ahead(trigger, DateTime.utc_now()) do
      triggers
      |> scheduler()
      |> GenServer.call({:set, agent_id, trigger})
    end
  end

  @doc """
  Removes a trigger. Returns `{:error, :not_found}` if there's none.

      :ok = Wardrik.Triggers.remove(MyApp.Triggers, agent_id: "agt_digest", name: "daily")
  """
  @spec remove(atom(), agent_id: String.t(), name: String.t()) ::
          :ok | {:error, :not_found | term()}
  def remove(triggers, args) do
    agent_id = Keyword.fetch!(args, :agent_id)
    name = Keyword.fetch!(args, :name)

    triggers
    |> scheduler()
    |> GenServer.call({:remove, agent_id, name})
  end

  @doc """
  Pauses a trigger: it doesn't run, and its webhook turns requests away with
  `{:error, :paused}`, until `resume/2`. It keeps what its source has seen.

      :ok = Wardrik.Triggers.pause(MyApp.Triggers, agent_id: "agt_digest", name: "daily")

  Returns `:unchanged` if it's paused already, or `{:error, :not_found}` if there's none. A
  trigger with `max_failures` pauses itself too.
  """
  @spec pause(atom(), agent_id: String.t(), name: String.t()) ::
          :ok | :unchanged | {:error, :not_found | term()}
  def pause(triggers, args) do
    agent_id = Keyword.fetch!(args, :agent_id)
    name = Keyword.fetch!(args, :name)

    triggers
    |> scheduler()
    |> GenServer.call({:pause, agent_id, name})
  end

  @doc """
  Starts a paused trigger again, with its failures in a row set back to none. Its next run is the
  first after now: runs it missed while paused don't run.

      :ok = Wardrik.Triggers.resume(MyApp.Triggers, agent_id: "agt_digest", name: "daily")

  Returns `:unchanged` if it isn't paused, or `{:error, :not_found}` if there's none.
  """
  @spec resume(atom(), agent_id: String.t(), name: String.t()) ::
          :ok | :unchanged | {:error, :not_found | String.t() | term()}
  def resume(triggers, args) do
    agent_id = Keyword.fetch!(args, :agent_id)
    name = Keyword.fetch!(args, :name)

    triggers
    |> scheduler()
    |> GenServer.call({:resume, agent_id, name})
  end

  @doc """
  Returns the triggers of `agent_id`, each with its next run. The next run of a webhook, of an
  `at` that has run, or of a paused trigger is `nil`. A trigger that polls a source `triggers`
  weren't started with is left out.
  """
  @spec list(atom(), String.t()) :: [{Trigger.t(), DateTime.t() | nil}]
  def list(triggers, agent_id) do
    settings = settings(triggers)

    for record <- Records.records(settings.store, agent_id),
        {:ok, trigger} <- [Records.trigger(record, settings.sources)],
        do: {trigger, Records.next_at(record)}
  end

  @doc """
  Returns each trigger of `agent_id` with when it runs next, when its last run ended, and how that
  run went, sorted by trigger name.

      Wardrik.Triggers.runs(MyApp.Triggers, "agt_digest")
      #=> [%Wardrik.Triggers.Runs{name: "daily", next_at: ~U[2026-11-04 09:00:00Z], ...}]
  """
  @spec runs(atom(), String.t()) :: [Wardrik.Triggers.Runs.t()]
  def runs(triggers, agent_id) do
    triggers
    |> settings()
    |> Map.fetch!(:store)
    |> Records.records(agent_id)
    |> Enum.map(fn record ->
      {last_at, last_status} = Records.last_run(record) || {nil, nil}
      {paused_at, paused_reason} = Records.read_pause(record) || {nil, nil}

      %Wardrik.Triggers.Runs{
        name: record["trigger"]["name"],
        next_at: Records.next_at(record),
        last_at: last_at,
        last_status: last_status,
        paused_at: paused_at,
        paused_reason: paused_reason
      }
    end)
    |> Enum.sort_by(& &1.name)
  end

  @doc """
  Returns the sources that a trigger may poll: the feed source first, then each source in
  `:sources`. It takes the same options as `start_link/1` and reads only those options, so the
  triggers don't need to be started.

      Wardrik.Triggers.sources(sources: [{MyApp.Inbox, []}])
      #=> [{Wardrik.Triggers.Feed, []}, {MyApp.Inbox, []}]
  """
  @spec sources(keyword()) :: [{module(), keyword()}]
  def sources(opts) do
    req_options = Keyword.get(opts, :req_options, [])
    more = Keyword.get(opts, :sources, [])
    [{Feed, req_options} | more]
  end

  @doc """
  Returns when each of `agent_ids` next runs on a schedule, in one read. Agents with no
  scheduled trigger are left out.

      Wardrik.Triggers.next_runs(MyApp.Triggers, ["agt_digest", "agt_triage"])
      #=> %{"agt_digest" => ~U[2026-11-04 09:00:00Z]}
  """
  @spec next_runs(atom(), [String.t()]) :: %{String.t() => DateTime.t()}
  def next_runs(triggers, agent_ids) do
    wanted = MapSet.new(agent_ids)
    %{store: store} = settings(triggers)

    for %{"agent_id" => agent_id} = record <- read_records(store, agent_ids),
        agent_id in wanted,
        next_at <- [Records.next_at(record)],
        next_at != nil,
        reduce: %{} do
      runs -> Map.update(runs, agent_id, next_at, &Enum.min([&1, next_at], DateTime))
    end
  end

  defp read_records(store, [agent_id]), do: Records.records(store, agent_id)
  defp read_records(store, _agent_ids), do: Records.records(store)

  @doc """
  Returns when the next trigger runs, of every agent's, or `nil` if none runs on a schedule.

      Wardrik.Triggers.next_at(MyApp.Triggers)
      #=> ~U[2026-11-04 09:00:00Z]
  """
  @spec next_at(atom()) :: DateTime.t() | nil
  def next_at(triggers) do
    triggers
    |> settings()
    |> Map.fetch!(:store)
    |> Records.records()
    |> Enum.map(&Records.next_at/1)
    |> Enum.reject(&is_nil/1)
    |> Enum.min(DateTime, fn -> nil end)
  end

  @doc """
  Asks the agent about a request sent to its webhook trigger.

      Wardrik.Triggers.deliver(MyApp.Triggers,
        agent_id: "agt_digest",
        name: "issues",
        request: %{body: body, headers: headers}
      )

    * `:ok` - asked, already asked about this request, or its body doesn't match the webhook's
      `when`.
    * `{:error, :not_found}` - no such webhook trigger, or the request fails to verify.
    * `{:error, :paused}` - the trigger is paused. See `pause/2`.
    * `{:error, status}` - the agent wasn't asked, for a reason such as `:busy`.
  """
  @spec deliver(atom(),
          agent_id: String.t(),
          name: String.t(),
          request: Wardrik.Triggers.Webhook.request()
        ) :: :ok | {:error, :not_found | :paused | :busy | :no_agent | :failed}
  def deliver(triggers, args) do
    triggers
    |> settings()
    |> Run.webhook(args)
  end

  @doc "Returns the IDs of the agents with a trigger, each once."
  @spec agents(atom()) :: [String.t()]
  def agents(triggers) do
    triggers
    |> settings()
    |> Map.fetch!(:store)
    |> Records.all()
    |> Enum.map(&elem(&1, 0))
    |> Enum.uniq()
  end

  @doc "Re-reads every trigger from the store now."
  @spec reconcile(atom()) :: :ok
  def reconcile(triggers) do
    triggers
    |> scheduler()
    |> GenServer.call(:reconcile)
  end

  @impl Supervisor
  def init(opts) do
    settings = %{
      store: Wardrik.Store.scope(opts.store, "wardrik_triggers", format: Records),
      target: opts.target,
      handoff: opts.handoff,
      sources: sources(req_options: opts.req_options, sources: opts.sources),
      reconcile: opts.reconcile,
      tasks: Module.concat(opts.name, "Tasks"),
      scheduler: scheduler(opts.name)
    }

    table = table(opts.name)
    :ets.new(table, [:named_table, :protected, read_concurrency: true])
    true = :ets.insert(table, {:settings, settings})

    children = [{Task.Supervisor, name: settings.tasks}, {Scheduler, settings}]
    Supervisor.init(children, strategy: :rest_for_one)
  end

  defp scheduler(triggers), do: Module.concat(triggers, "Scheduler")
  defp table(triggers), do: Module.concat(triggers, "Settings")

  defp settings(triggers) do
    table = table(triggers)
    [{:settings, settings}] = :ets.lookup(table, :settings)
    settings
  rescue
    ArgumentError ->
      reraise ArgumentError,
              "#{inspect(triggers)} isn't started. Add {Wardrik.Triggers, name: #{inspect(triggers)}, store: store, target: target} to your supervision tree, ahead of what uses it.",
              __STACKTRACE__
  end

  defp decode_trigger(triggers, fields, opts) do
    %{sources: sources} = settings(triggers)
    index = Keyword.get(opts, :index, 1)
    zone = Keyword.get(opts, :timezone, "Etc/UTC")
    Trigger.decode(fields, sources: sources, index: index, timezone: zone)
  end

  defp ahead(%Trigger{clock: {:at, _at} = clock, timezone: timezone} = trigger, now) do
    if Clock.next(clock, timezone, now),
      do: :ok,
      else: {:error, "at #{trigger.at}#{format_zone(trigger)} has passed"}
  end

  defp ahead(_trigger, _now), do: :ok

  defp format_zone(%Trigger{clock: clock, timezone: timezone}),
    do: if(Clock.instant?(clock), do: "", else: " " <> timezone)

  defp decode_all(triggers, fields, opts) do
    fields
    |> Enum.with_index(1)
    |> Enum.map(fn {trigger, index} ->
      decode_trigger(triggers, trigger, Keyword.put(opts, :index, index))
    end)
    |> Enum.reduce({:ok, []}, &collect/2)
    |> reverse()
  end

  defp collect({:ok, trigger}, {:ok, triggers}), do: {:ok, [trigger | triggers]}
  defp collect({:error, why}, {:ok, _triggers}), do: {:error, why}
  defp collect(_result, error), do: error

  defp reverse({:ok, triggers}), do: {:ok, Enum.reverse(triggers)}
  defp reverse(error), do: error

  defp set_all(triggers, agent_id, decoded) do
    Enum.reduce_while(decoded, :ok, fn trigger, :ok ->
      case GenServer.call(scheduler(triggers), {:set, agent_id, trigger}) do
        {:ok, _trigger} -> {:cont, :ok}
        error -> {:halt, error}
      end
    end)
  end

  defp remove_others(triggers, agent_id, keeping) do
    store = settings(triggers).store

    store
    |> Records.of(agent_id)
    |> Enum.reject(&(&1 in keeping))
    |> Enum.reduce_while(:ok, fn name, :ok ->
      case remove(triggers, agent_id: agent_id, name: name) do
        {:error, reason} when reason != :not_found -> {:halt, {:error, reason}}
        _removed -> {:cont, :ok}
      end
    end)
  end
end

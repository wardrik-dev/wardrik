defmodule Wardrik.Triggers.Run do
  @moduledoc false

  alias Wardrik.Triggers.Polled
  alias Wardrik.Triggers.Records
  alias Wardrik.Triggers.Source.Poll
  alias Wardrik.Triggers.Target
  alias Wardrik.Triggers.Trigger
  alias Wardrik.Triggers.Webhook

  require Logger

  @lateness 60
  @outside_labels ["outside"]
  @remembered 500

  @enforce_keys [:settings, :agent_id, :trigger]
  defstruct @enforce_keys

  @doc """
  Runs `:agent_id`'s `:trigger`, which was due at `:due`, at `:now`.

      Run.clock(settings, agent_id: "agt_digest", trigger: trigger, due: due, now: now)

  A run more than a minute late with `missed: :skip` returns `:missed` and asks nothing.
  """
  @spec clock(map(),
          agent_id: String.t(),
          trigger: Trigger.t(),
          due: DateTime.t(),
          now: DateTime.t()
        ) :: Trigger.status()
  def clock(settings, args) do
    agent_id = Keyword.fetch!(args, :agent_id)
    %Trigger{} = trigger = Keyword.fetch!(args, :trigger)
    now = Keyword.fetch!(args, :now)
    due = Keyword.fetch!(args, :due)

    run = %__MODULE__{settings: settings, agent_id: agent_id, trigger: trigger}
    late? = DateTime.diff(now, due) > @lateness

    run
    |> ask_unless_missed(late?)
    |> report_fired(run)
  end

  @doc "Asks the agent about a webhook request. See `Wardrik.Triggers.deliver/2`."
  @spec webhook(map(), agent_id: String.t(), name: String.t(), request: Webhook.request()) ::
          :ok | {:error, :not_found | :paused | :busy | :no_agent | :failed}
  def webhook(settings, args) do
    agent_id = Keyword.fetch!(args, :agent_id)
    name = Keyword.fetch!(args, :name)
    request = Keyword.fetch!(args, :request)

    with {:ok, record} <- record(settings, agent_id, name),
         {:ok, %Trigger{webhook: %{} = webhook} = trigger} <-
           Records.trigger(record, settings.sources),
         run = %__MODULE__{settings: settings, agent_id: agent_id, trigger: trigger},
         :ok <- verify(run, request) do
      id = Webhook.id(request)

      cond do
        Records.read_pause(record) ->
          {:error, :paused}

        id in Map.get(record, "delivered", []) ->
          :ok

        Webhook.matches?(request, webhook.when) ->
          deliver(run, id, request)

        true ->
          report_fired(:unmatched, run)
          :ok
      end
    else
      {:ok, %Trigger{}} -> {:error, :not_found}
      {:error, _not_found_or_unread} -> {:error, :not_found}
    end
  end

  defp ask_unless_missed(%__MODULE__{trigger: %Trigger{missed: :skip}}, true), do: :missed

  defp ask_unless_missed(%__MODULE__{trigger: %Trigger{polled: %Polled{}}} = run, _late?),
    do: poll_and_ask(run)

  defp ask_unless_missed(run, _late?), do: ask_prompt(run)

  defp poll_and_ask(%__MODULE__{trigger: %Trigger{polled: polled}} = run) do
    %Polled{source: {module, opts}, settings: settings} = polled
    kept = read_kept(run)

    %Poll{agent: run.agent_id, settings: settings, kept: kept}
    |> module.poll(opts)
    |> handle_poll(run)
  end

  defp handle_poll({:new, outside, kept}, run) do
    save_kept(run, kept)
    ask_about(outside, run)
  end

  defp handle_poll({:nothing_new, kept}, run) do
    save_kept(run, kept)
    :nothing_new
  end

  defp handle_poll({:error, why}, run) do
    Logger.warning(
      "#{run.agent_id}'s trigger #{run.trigger.name} couldn't poll its source: #{why}"
    )

    :failed
  end

  defp read_kept(run) do
    key = record_key(run)

    case Records.lookup(run.settings.store, key) do
      {record, _vsn} -> record["polled"]
      nil -> nil
    end
  end

  defp save_kept(run, kept) do
    key = record_key(run)
    {:ok, _record} = Records.update(run.settings.store, key, &Map.put(&1, "polled", kept))
  end

  defp record(settings, agent_id, name) do
    case Records.lookup(settings.store, agent_id: agent_id, name: name) do
      {record, _vsn} -> {:ok, record}
      nil -> {:error, :not_found}
    end
  end

  defp verify(%__MODULE__{trigger: %Trigger{webhook: webhook} = trigger} = run, request) do
    with {:ok, secret} <- resolve_secret(run, webhook.secret),
         :ok <-
           Webhook.verify(request,
             verify: webhook.verify,
             secret: secret,
             now: DateTime.utc_now()
           ) do
      :ok
    else
      {:error, why} ->
        Logger.info(
          "A request to #{run.agent_id}'s trigger #{trigger.name} didn't verify: #{why}"
        )

        {:error, :not_found}
    end
  end

  defp resolve_secret(%__MODULE__{settings: %{target: {module, opts}}} = run, "${" <> named) do
    name = String.trim_trailing(named, "}")
    secret = %Target.Secret{agent: run.agent_id, name: name}

    case module.resolve_secret(secret, opts) do
      {:ok, secret} -> {:ok, secret}
      :error -> {:error, "its secret #{name} isn't held"}
    end
  end

  defp deliver(run, id, request) do
    run
    |> build_ask()
    |> add_outside(Webhook.outside(request))
    |> Map.put(:body, request.body)
    |> send_ask(run)
    |> report_fired(run)
    |> remember_asked(run, id)
    |> answer()
  end

  defp remember_asked(:asked, run, id) do
    remember =
      &Map.update(&1, "delivered", [id], fn ids -> Enum.take([id | ids], @remembered) end)

    {:ok, _record} = Records.update(run.settings.store, record_key(run), remember)
    :asked
  end

  defp remember_asked(status, _run, _id), do: status

  defp answer(:asked), do: :ok
  defp answer(status), do: {:error, status}

  defp ask_prompt(run) do
    run
    |> build_ask()
    |> send_ask(run)
  end

  defp ask_about(outside, run) do
    run
    |> build_ask()
    |> add_outside(outside)
    |> send_ask(run)
  end

  defp build_ask(%__MODULE__{agent_id: agent_id, trigger: trigger}) do
    instructions = prompt(trigger)

    %Target.Ask{
      agent: agent_id,
      prompt: instructions,
      instructions: instructions,
      trigger: trigger.name,
      overlap: trigger.overlap,
      conversation: choose_conversation(trigger)
    }
  end

  defp choose_conversation(%Trigger{history: :clear, name: name}) do
    random = :crypto.strong_rand_bytes(5)
    suffix = Base.encode32(random, case: :lower, padding: false)
    name <> "-" <> suffix
  end

  defp choose_conversation(%Trigger{history: :keep, ask_in: conversation}), do: conversation

  defp add_outside(%Target.Ask{} = ask, outside),
    do: %{
      ask
      | prompt: ask.prompt <> "\n\n" <> outside,
        outside: outside,
        labels: @outside_labels
    }

  defp send_ask(ask, run) do
    ask
    |> hand_off_or_ask(run.settings)
    |> log_error_as_failed(run)
  end

  defp hand_off_or_ask(ask, settings) do
    case hand_off(ask, settings) do
      :pass -> ask_target(ask, settings)
      status -> status
    end
  end

  defp hand_off(ask, %{handoff: {module, opts}}), do: module.handoff(ask, opts)
  defp hand_off(_ask, _settings), do: :pass

  defp ask_target(ask, %{target: {module, opts}}), do: module.ask(ask, opts)

  defp log_error_as_failed({:error, reason}, run) do
    Logger.warning("#{run.agent_id}'s trigger #{run.trigger.name} failed: #{inspect(reason)}")
    :failed
  end

  defp log_error_as_failed(status, _run), do: status

  defp prompt(%Trigger{prompt: nil, prompt_file: file}), do: "Read #{file}, and do what it says."
  defp prompt(%Trigger{prompt: prompt}), do: prompt

  # Returns whether this run paused the trigger: the failures it counted reached max_failures.
  defp record_run(%__MODULE__{trigger: trigger} = run, status) do
    now = DateTime.utc_now()

    update = fn record ->
      record
      |> Records.put_last_run(now, status)
      |> Records.count_run(status)
      |> pause_on_failures(trigger.max_failures, now)
    end

    case Records.update(run.settings.store, record_key(run), update) do
      {:ok, %{"failures" => failures, "paused" => %{"reason" => "failures"}}} ->
        failures == trigger.max_failures

      {:ok, _record} ->
        false

      {:error, :not_found} ->
        false
    end
  end

  defp pause_on_failures(%{"failures" => failures} = record, max, now)
       when is_integer(max) and failures >= max,
       do: Records.pause(record, now, :failures)

  defp pause_on_failures(record, _max, _now), do: record

  defp record_key(%__MODULE__{agent_id: agent_id, trigger: trigger}),
    do: [agent_id: agent_id, name: trigger.name]

  defp report_fired(
         status,
         %__MODULE__{settings: %{target: {module, opts}}, trigger: trigger} = run
       ) do
    fired = %Target.Fired{
      agent: run.agent_id,
      trigger: trigger.name,
      status: status,
      last: match?({:at, _at}, trigger.clock),
      paused: record_run(run, status)
    }

    :ok = module.handle_fired(fired, opts)

    :telemetry.execute([:wardrik_triggers, :fired], %{}, %{
      agent_id: fired.agent,
      trigger: fired.trigger,
      status: fired.status
    })

    fired.status
  end
end

defmodule Wardrik.Triggers.Run do
  @moduledoc false

  alias Wardrik.Triggers.Feed
  alias Wardrik.Triggers.Records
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
          :ok | {:error, :not_found | :busy | :no_agent | :failed}
  def webhook(settings, args) do
    agent_id = Keyword.fetch!(args, :agent_id)
    name = Keyword.fetch!(args, :name)
    request = Keyword.fetch!(args, :request)

    with {:ok, record} <- record(settings, agent_id, name),
         %Trigger{webhook: %{} = webhook} = trigger <- Records.trigger(record),
         run = %__MODULE__{settings: settings, agent_id: agent_id, trigger: trigger},
         :ok <- verify(run, request) do
      id = Webhook.id(request)

      cond do
        id in Map.get(record, "delivered", []) ->
          :ok

        Webhook.matches?(request, webhook.conditions) ->
          deliver(run, id, request)

        true ->
          report_fired(:unmatched, run)
          :ok
      end
    else
      %Trigger{} -> {:error, :not_found}
      {:error, :not_found} -> {:error, :not_found}
    end
  end

  defp ask_unless_missed(%__MODULE__{trigger: %Trigger{missed: :skip}}, true), do: :missed

  defp ask_unless_missed(%__MODULE__{trigger: %Trigger{feeds: [_ | _]}} = run, _late?),
    do: ask_about_new_entries(run)

  defp ask_unless_missed(run, _late?), do: ask_prompt(run)

  defp ask_about_new_entries(%__MODULE__{settings: settings, trigger: trigger} = run) do
    record = Records.lookup(settings.store, record_key(run))

    kept =
      if record do
        record
        |> elem(0)
        |> Map.get("feeds", %{})
      else
        %{}
      end

    read = Map.new(trigger.feeds, &{&1, fetch(settings, &1, Map.get(kept, &1))})
    new = for {_url, {:ok, entries, _state}} <- read, entry <- entries, do: entry

    :ok =
      Records.update(settings.store, record_key(run), &Map.put(&1, "feeds", feeds(kept, read)))

    cond do
      Enum.all?(read, &match?({_url, {:error, _why}}, &1)) ->
        :failed

      new == [] ->
        :nothing_new

      true ->
        new
        |> Feed.outside()
        |> ask_about(run)
    end
  end

  defp fetch(settings, url, kept) do
    headers = conditional(kept)

    case Req.get(
           url,
           [headers: headers, retry: :transient, max_retries: 3] ++ settings.req_options
         ) do
      {:ok, %{status: 304}} -> {:ok, [], kept}
      {:ok, %{status: 200, body: body} = response} -> fresh(url, body, response, kept)
      {:ok, %{status: status}} -> unread(url, "it answered #{status}")
      {:error, error} -> unread(url, Exception.message(error))
    end
  end

  defp fresh(url, body, response, kept) do
    case Feed.parse(body) do
      {:ok, entries} -> note(entries, response, kept)
      {:error, why} -> unread(url, why)
    end
  end

  defp note(entries, response, nil) do
    seen =
      entries
      |> Enum.map(& &1.id)
      |> Enum.take(@remembered)

    {:ok, [], state(response, seen)}
  end

  defp note(entries, response, kept) do
    {new, seen} = Feed.filter_unseen(entries, kept["seen"])
    {:ok, new, state(response, seen)}
  end

  defp unread(url, why) do
    Logger.warning("The feed #{url} wasn't read: #{why}")
    {:error, why}
  end

  defp state(response, seen) do
    etag = Req.Response.get_header(response, "etag")
    modified = Req.Response.get_header(response, "last-modified")
    %{"seen" => seen, "etag" => List.first(etag), "modified" => List.first(modified)}
  end

  defp conditional(nil), do: []

  defp conditional(kept) do
    headers = [{"if-none-match", kept["etag"]}, {"if-modified-since", kept["modified"]}]
    Enum.reject(headers, fn {_name, value} -> is_nil(value) end)
  end

  defp feeds(kept, read) do
    states =
      Map.new(read, fn
        {url, {:ok, _entries, state}} -> {url, state}
        {url, {:error, _why}} -> {url, Map.get(kept, url)}
      end)

    Map.reject(states, fn {_url, state} -> is_nil(state) end)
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
    secret = %Target.Secret{agent: run.agent_id, name: String.trim_trailing(named, "}")}

    case module.resolve_secret(secret, opts) do
      {:ok, secret} -> {:ok, secret}
      :error -> {:error, "its secret #{named} isn't held"}
    end
  end

  defp deliver(run, id, request) do
    request
    |> Webhook.outside()
    |> ask_about(run)
    |> report_fired(run)
    |> remember_asked(run, id)
    |> answer()
  end

  defp remember_asked(:asked, run, id) do
    remember =
      &Map.update(&1, "delivered", [id], fn ids -> Enum.take([id | ids], @remembered) end)

    :ok = Records.update(run.settings.store, record_key(run), remember)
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
      conversation: trigger.ask_in
    }
  end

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
      last: match?({:at, _at}, trigger.clock)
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

defmodule Wardrik.Triggers.Run do
  @moduledoc false

  alias Wardrik.Triggers.Feed
  alias Wardrik.Triggers.Records
  alias Wardrik.Triggers.Target
  alias Wardrik.Triggers.Trigger
  alias Wardrik.Triggers.Webhook

  require Logger

  @lateness 60
  @outside ["outside"]
  @remembered 500

  # What every step of one run reads: the triggers' settings, and whose trigger it is.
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
    fire(run, run(run, DateTime.diff(now, due) > @lateness))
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
          pass_over(run)
      end
    else
      %Trigger{} -> {:error, :not_found}
      {:error, :not_found} -> {:error, :not_found}
    end
  end

  defp run(%__MODULE__{trigger: %Trigger{missed: :skip}}, true), do: :missed
  defp run(%__MODULE__{trigger: %Trigger{feeds: [_ | _]}} = run, _late), do: read(run)
  defp run(run, _late), do: ask(run)

  defp read(%__MODULE__{settings: settings, trigger: trigger} = run) do
    record = Records.lookup(settings.store, key(run))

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

    :ok = Records.update(settings.store, key(run), &Map.put(&1, "feeds", feeds(kept, read)))

    cond do
      Enum.all?(read, &match?({_url, {:error, _why}}, &1)) ->
        :failed

      new == [] ->
        :nothing_new

      true ->
        ask(run, Feed.outside(new))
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

  defp pass_over(run) do
    fire(run, :unmatched)
    :ok
  end

  defp deliver(run, id, request) do
    status = fire(run, ask(run, Webhook.outside(request)))

    if status == :asked do
      remember =
        &Map.update(&1, "delivered", [id], fn ids -> Enum.take([id | ids], @remembered) end)

      :ok = Records.update(run.settings.store, key(run), remember)
    end

    answer(status)
  end

  defp answer(:asked), do: :ok
  defp answer(status), do: {:error, status}

  # A trigger on a clock asks its own prompt.
  defp ask(run), do: put(run, asking(run))

  # What came from outside, a feed's entries or a webhook's body, is written under the trigger's
  # own prompt, and kept apart on the ask too.
  defp ask(run, outside) do
    ask = asking(run)
    put(run, %{ask | prompt: ask.prompt <> "\n\n" <> outside, outside: outside, labels: @outside})
  end

  defp asking(%__MODULE__{agent_id: agent_id, trigger: trigger}) do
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

  # The host's handoff takes the ask first, where there is one.
  defp put(%__MODULE__{settings: %{target: {module, opts}} = settings} = run, ask) do
    status =
      case handoff(settings, ask) do
        :pass -> module.ask(ask, opts)
        status -> status
      end

    case status do
      {:error, reason} ->
        Logger.warning("#{run.agent_id}'s trigger #{run.trigger.name} failed: #{inspect(reason)}")
        :failed

      status ->
        status
    end
  end

  defp handoff(%{handoff: {module, opts}}, ask), do: module.handoff(ask, opts)
  defp handoff(_settings, _ask), do: :pass

  defp prompt(%Trigger{prompt: nil, prompt_file: file}), do: "Read #{file}, and do what it says."
  defp prompt(%Trigger{prompt: prompt}), do: prompt

  defp key(%__MODULE__{agent_id: agent_id, trigger: trigger}),
    do: [agent_id: agent_id, name: trigger.name]

  defp fire(%__MODULE__{settings: %{target: {module, opts}}, trigger: trigger} = run, status) do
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

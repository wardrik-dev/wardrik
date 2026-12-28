defmodule Wardrik.Spending do
  @moduledoc false

  @behaviour Wardrik.Middleware

  alias Wardrik.Context

  @impl Wardrik.Middleware
  def call(%Context{subagent: name} = context, next, _instance) when is_binary(name),
    do: next.(context)

  def call(%Context{step: :generate} = context, next, instance),
    do: handle_count(context, next, instance)

  def call(%Context{step: {:tool_call, _call}} = context, next, instance),
    do: handle_count(context, next, instance)

  def call(context, next, _instance), do: next.(context)

  defp handle_count(context, next, instance) do
    case next.(context) do
      {:ok, after_step} = done ->
        wardrik = Wardrik.Instance.fetch!(instance)
        count(wardrik, context.agent_id, context.measurements, after_step.measurements)
        done

      other ->
        other
    end
  end

  @doc """
  Adds what the agent `id` spent from the measurements `before` to `measured`, for a step the
  middleware doesn't count.
  """
  @spec count(Wardrik.t(), String.t(), map(), map()) :: :ok
  def count(wardrik, id, before, measured), do: spend(wardrik, id, compute_gain(before, measured))

  @doc """
  Returns what the agent `id` spent today.

      Wardrik.Spending.today(wardrik, "agt_triage")
      #=> %{"tokens" => 12_400, "usd" => 0.03}
  """
  @spec today(Wardrik.t(), String.t()) :: %{String.t() => number()}
  def today(wardrik, id) do
    wardrik
    |> by_agent([id])
    |> Map.fetch!(id)
  end

  @doc "Returns what each of `ids` spent today, by ID, in one read."
  @spec by_agent(Wardrik.t(), [String.t()]) :: %{String.t() => %{String.t() => number()}}
  def by_agent(wardrik, ids) do
    today = today()
    store = store(wardrik)
    found = Wardrik.Store.lookup_many(store, Enum.map(ids, &key/1))

    Map.new(ids, fn id ->
      case found[key(id)] do
        {%{"day" => ^today} = spent, _vsn} -> {id, Map.take(spent, ["tokens", "usd"])}
        _none -> {id, %{"tokens" => 0, "usd" => 0}}
      end
    end)
  end

  @doc "Deletes what the agent `id` spent, for example when it's forgotten."
  @spec delete(Wardrik.t(), String.t()) :: :ok | {:error, term()}
  def delete(wardrik, id) do
    wardrik
    |> store()
    |> Wardrik.Store.delete(key(id))
  end

  defp compute_gain(before, measured) do
    Map.new([:input_tokens, :output_tokens, :usd], fn key ->
      {key, Map.get(measured, key, 0) - Map.get(before, key, 0)}
    end)
  end

  defp spend(_wardrik, _id, %{input_tokens: 0, output_tokens: 0, usd: 0}), do: :ok

  defp spend(wardrik, id, gained) do
    tokens = gained.input_tokens + gained.output_tokens
    add(store(wardrik), key(id), tokens, gained.usd)
  end

  defp add(store, key, tokens, usd) do
    {spent, vsn} = current(Wardrik.Store.lookup(store, key))
    added = %{spent | "tokens" => spent["tokens"] + tokens, "usd" => spent["usd"] + usd}

    case Wardrik.Store.put(store, key, added, if_vsn: vsn) do
      {:ok, _vsn} -> :ok
      {:error, :conflict} -> add(store, key, tokens, usd)
    end
  end

  defp current({%{"day" => day} = spent, vsn}) do
    if day == today(), do: {spent, vsn}, else: {fresh(), vsn}
  end

  defp current(nil), do: {fresh(), nil}

  defp fresh, do: %{"day" => today(), "tokens" => 0, "usd" => 0}

  defp today, do: Date.to_iso8601(Date.utc_today())

  defp key(id), do: "spending/" <> id
  defp store(%Wardrik{store: store}), do: Wardrik.Store.scope(store, "wardrik")
end

defmodule WardrikGateway.State do
  @moduledoc false

  # Limits are per minute. A bucket lets a minute's worth through at once, then spaces the rest.
  @window 60_000

  @enforce_keys [:settings]
  defstruct [:settings, breakers: %{}, buckets: %{}, in_flight: %{}, holders: %{}, waiting: []]

  @type t() :: %__MODULE__{
          settings: map(),
          breakers: map(),
          buckets: map(),
          in_flight: %{String.t() => pos_integer()},
          holders: %{reference() => String.t()},
          waiting: [request()]
        }
  @type outcome() ::
          {:ok, non_neg_integer()}
          | {:limited, non_neg_integer()}
          | :failed
          | :hopeless
          | :parked
  @type event() :: {[atom()], map()}
  @type request() :: %{
          :ref => reference(),
          :caller => GenServer.from(),
          :models => [String.t()],
          :deadline => integer(),
          optional(:since) => integer()
        }
  @type admission() :: %{
          ref: reference(),
          hold: non_neg_integer(),
          queued: non_neg_integer(),
          full: [String.t()]
        }
  @type answer() :: {request(), {:go, String.t(), admission()} | :unavailable}

  @spec new(map()) :: t()
  def new(settings), do: %__MODULE__{settings: settings}

  @spec configure(t(), map()) :: t()
  def configure(state, settings), do: %{state | settings: settings}

  @doc "Returns the models a call to `model` tries, in order, and how long it may wait in all."
  @spec plan(t(), String.t()) :: {[String.t()], non_neg_integer()}
  def plan(%__MODULE__{settings: settings}, model),
    do: {[model | Map.get(settings.fallbacks, model, [])], settings.wait}

  @doc """
  Queues a call to the first of `request.models` that can take it, then serves the queue. A call
  that can't go waits until `request.deadline`.
  """
  @spec request(t(), request(), integer()) :: {[answer()], t()}
  def request(state, request, now),
    do: serve(%{state | waiting: state.waiting ++ [Map.put(request, :since, now)]}, now)

  @doc """
  Answers each waiting call, oldest first, that can go now or can't go before its deadline. A call
  goes to the first model that has a free slot, lets it through its breaker and has room at its
  provider. Failing that, the first such model whose provider has room by the deadline, which
  `admission.hold` says to wait for.
  """
  @spec serve(t(), integer()) :: {[answer()], t()}
  def serve(state, now) do
    {answers, waiting, state} =
      Enum.reduce(state.waiting, {[], [], state}, fn waiter, {answers, waiting, state} ->
        case admit(state, waiter.models, remaining(waiter, now), now) do
          {:go, model, admission, state} ->
            admission = Map.merge(admission, %{ref: waiter.ref, queued: now - waiter.since})
            {[{waiter, {:go, model, admission}} | answers], waiting, take(state, waiter, model)}

          {:wait, _soonest} ->
            {answers, [waiter | waiting], state}

          :unavailable ->
            {[{waiter, :unavailable} | answers], waiting, state}
        end
      end)

    {Enum.reverse(answers), %{state | waiting: Enum.reverse(waiting)}}
  end

  @doc """
  Returns the milliseconds until a waiting call could go without a slot freeing, or reaches its
  deadline. `nil` when none waits.
  """
  @spec wake(t(), integer()) :: non_neg_integer() | nil
  def wake(state, now) do
    state.waiting
    |> Enum.map(fn waiter ->
      remaining = remaining(waiter, now)

      case admit(state, waiter.models, remaining, now) do
        {:wait, soonest} -> min(soonest || remaining, remaining)
        _answered -> 0
      end
    end)
    |> Enum.min(fn -> nil end)
  end

  @doc "Frees the slot `ref` holds, or drops `ref` from the queue."
  @spec release(t(), reference()) :: t()
  def release(state, ref) do
    case Map.pop(state.holders, ref) do
      {nil, _holders} ->
        %{state | waiting: Enum.reject(state.waiting, &(&1.ref == ref))}

      {model, holders} ->
        in_flight =
          case Map.fetch!(state.in_flight, model) do
            1 -> Map.delete(state.in_flight, model)
            count -> Map.put(state.in_flight, model, count - 1)
          end

        %{state | holders: holders, in_flight: in_flight}
    end
  end

  defp remaining(waiter, now), do: max(waiter.deadline - now, 0)

  defp take(state, waiter, model) do
    %{
      state
      | holders: Map.put(state.holders, waiter.ref, model),
        in_flight: Map.update(state.in_flight, model, 1, &(&1 + 1))
    }
  end

  defp admit(state, models, remaining, now) do
    looks = look_until_free(state, models, now)

    chosen =
      Enum.find(looks, &match?({:free, _model, 0, _state}, &1)) ||
        Enum.find(looks, &match?({:free, _model, wait, _state} when wait <= remaining, &1))

    case chosen do
      {:free, model, hold, state} -> {:go, model, %{hold: hold, full: full(looks, model)}, state}
      nil -> wait(looks, remaining)
    end
  end

  # Stops at the first model that can take the call now: the models after it don't matter.
  defp look_until_free(state, models, now) do
    models
    |> Enum.reduce_while([], fn model, looks ->
      case look(state, model, now) do
        {:free, _model, 0, _state} = free -> {:halt, [free | looks]}
        look -> {:cont, [look | looks]}
      end
    end)
    |> Enum.reverse()
  end

  # What a call to `model` meets: an open breaker, no free slot, or the wait for room at its
  # provider and the state that lets it go.
  defp look(state, model, now) do
    case breaker(state, model, now) do
      {:open, wait} ->
        {:open, wait}

      {:closed, breakers} ->
        if full?(state, model) do
          {:full, model}
        else
          provider = provider(model)
          {wait, bucket} = bucket(state, provider, now)

          {:free, model, wait,
           %{state | breakers: breakers, buckets: Map.put(state.buckets, provider, bucket)}}
        end
    end
  end

  defp full?(state, model), do: model_full?(state, model) or provider_full?(state, model)

  defp provider_full?(state, model) do
    provider = provider(model)
    in_flight = for {other, count} <- state.in_flight, provider(other) == provider, do: count
    Enum.sum(in_flight) >= state.settings.max_per_provider
  end

  defp model_full?(state, model) do
    case Map.fetch(state.settings.max_concurrency, model) do
      {:ok, most} -> Map.get(state.in_flight, model, 0) >= most
      :error -> false
    end
  end

  defp full(looks, model) do
    before = Enum.take_while(looks, &(not match?({:free, ^model, _wait, _state}, &1)))
    for {:full, full} <- before, do: full
  end

  # A call waits for the soonest breaker to close, or for a slot until its deadline.
  defp wait(looks, remaining) do
    soonest =
      looks
      |> Enum.flat_map(fn
        {:open, wait} -> [wait]
        {:free, _model, wait, _state} -> [wait]
        {:full, _model} -> []
      end)
      |> Enum.min(fn -> nil end)

    full? = Enum.any?(looks, &match?({:full, _model}, &1))

    if (is_integer(soonest) and soonest <= remaining) or (full? and remaining > 0),
      do: {:wait, soonest},
      else: :unavailable
  end

  @doc "Records how a call to `model` went. Returns the events it set off."
  @spec report(t(), String.t(), outcome(), integer()) :: {[event()], t()}
  def report(state, model, {:ok, tokens}, now) do
    events = if match?(%{until: _}, state.breakers[model]), do: [close(model)], else: []
    state = %{state | breakers: Map.delete(state.breakers, model)}
    {events, charge(state, provider(model), tokens, now)}
  end

  def report(state, model, {:limited, wait}, now) do
    {events, state} = report(state, model, :failed, now)
    provider = provider(model)
    bucket = Map.get(state.buckets, provider, %{})
    held = max(Map.get(bucket, :held, now), now + wait)
    {events, put_in(state.buckets[provider], Map.put(bucket, :held, held))}
  end

  def report(state, model, :failed, now) do
    breaker = Map.get(state.breakers, model, %{failures: []})
    {events, breaker} = fail(breaker, state.settings.breaker, model, now)
    {events, put_in(state.breakers[model], breaker)}
  end

  def report(state, _model, outcome, _now) when outcome in [:hopeless, :parked], do: {[], state}

  # A breaker is closed (failures within the window), open until a time, or probing: one call
  # was let through after it opened, and the rest wait on its answer.
  defp breaker(state, model, now) do
    case Map.get(state.breakers, model) do
      %{until: until} when until > now -> {:open, until - now}
      %{until: _expired} -> {:closed, probing(state, model, now)}
      _closed -> {:closed, state.breakers}
    end
  end

  defp probing(state, model, now),
    do:
      Map.put(state.breakers, model, %{
        probing: true,
        until: now + state.settings.breaker.open_for
      })

  defp fail(%{probing: true}, settings, model, now),
    do: {[open(model)], %{until: now + settings.open_for}}

  defp fail(%{until: _until} = open, _settings, _model, _now), do: {[], open}

  defp fail(%{failures: failures}, settings, model, now) do
    failures = [now | Enum.filter(failures, &(&1 > now - settings.within))]

    if length(failures) >= settings.failures,
      do: {[open(model)], %{until: now + settings.open_for}},
      else: {[], %{failures: failures}}
  end

  defp open(model), do: {[:wardrik_gateway, :breaker_opened], %{model: model}}
  defp close(model), do: {[:wardrik_gateway, :breaker_closed], %{model: model}}

  defp bucket(state, provider, now) do
    limits = Map.get(state.settings.limits, provider, [])
    bucket = Map.get(state.buckets, provider, %{})
    held = max(Map.get(bucket, :held, now) - now, 0)
    {requests, bucket} = reserve_request(bucket, limits[:requests_per_minute], now)
    tokens = max(Map.get(bucket, :tokens, now) - now - @window, 0)
    {ceil(Enum.max([held, requests, tokens])), bucket}
  end

  defp reserve_request(bucket, nil, _now), do: {0, bucket}

  defp reserve_request(bucket, per_minute, now) do
    interval = @window / per_minute
    due = max(Map.get(bucket, :requests, now), now)
    {max(due - now - (@window - interval), 0), Map.put(bucket, :requests, due + interval)}
  end

  defp charge(state, provider, tokens, now) do
    case state.settings.limits[provider][:tokens_per_minute] do
      nil ->
        state

      per_minute ->
        bucket = Map.get(state.buckets, provider, %{})
        spent = max(Map.get(bucket, :tokens, now), now) + tokens * @window / per_minute
        put_in(state.buckets[provider], Map.put(bucket, :tokens, spent))
    end
  end

  @doc ~s(Returns the provider of a model spec, such as `"anthropic"` for `"anthropic:claude-haiku-4-5"`.)
  @spec provider(String.t()) :: String.t()
  def provider(model) do
    model
    |> String.split(":", parts: 2)
    |> hd()
  end
end

defmodule WardrikGateway.State do
  @moduledoc false

  alias WardrikGateway.Line

  # Limits are per minute. A bucket lets a minute's worth through at once, then spaces the rest.
  @window 60_000

  @enforce_keys [:settings]
  defstruct [
    :settings,
    breakers: %{},
    buckets: %{},
    in_flight: %{},
    holders: %{},
    lines: %{},
    places: %{},
    arrivals: 0
  ]

  @type t() :: %__MODULE__{
          settings: map(),
          breakers: map(),
          buckets: map(),
          in_flight: %{String.t() => pos_integer()},
          holders: %{reference() => String.t()},
          lines: %{[String.t()] => Line.t()},
          places: %{reference() => {[String.t()], Line.arrival()}},
          arrivals: Line.arrival()
        }
  @type outcome() ::
          {:ok, non_neg_integer()}
          | {:limited, non_neg_integer()}
          | :failed
          | :hopeless
          | :parked
  @type event() :: {[atom()], map()}
  @type request() :: Line.request()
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
  def request(state, request, now) do
    state
    |> join(Map.put(request, :since, now))
    |> serve(now)
  end

  defp join(%{arrivals: arrival} = state, %{models: models} = request) do
    line =
      state.lines
      |> Map.get_lazy(models, &Line.new/0)
      |> Line.add(arrival, request)

    %{
      state
      | lines: Map.put(state.lines, models, line),
        places: Map.put(state.places, request.ref, {models, arrival}),
        arrivals: arrival + 1
    }
  end

  defp leave(state, ref) do
    {{models, arrival}, places} = Map.pop!(state.places, ref)

    line =
      state.lines
      |> Map.fetch!(models)
      |> Line.remove(arrival)

    lines =
      if Line.empty?(line),
        do: Map.delete(state.lines, models),
        else: Map.put(state.lines, models, line)

    %{state | lines: lines, places: places}
  end

  @doc """
  Answers each waiting call, oldest first, that can go now or can't go before its deadline. A call
  goes to the first model that has a free slot, lets it through its breaker and has room at its
  provider. Failing that, the first such model whose provider has room by the deadline, which
  `admission.hold` says to wait for.

  Calls to the same models wait in one line. Whether a call can go depends only on its models and
  its deadline, so serving looks at the front of each line, not at every call. While one of its
  models is full, a call waits until its deadline, because a slot can free at any moment. Otherwise
  it waits only if a breaker closes or a provider has room by then.
  """
  @spec serve(t(), integer()) :: {[answer()], t()}
  def serve(state, now), do: serve(state, now, [])

  defp serve(state, now, answers) do
    case find_next(state, now) do
      nil ->
        {expired, state} = expire(state, now)
        {Enum.reverse(answers, expired), state}

      {_arrival, request} ->
        {answer, state} = send_on(state, request, now)
        serve(state, now, [answer | answers])
    end
  end

  defp find_next(state, now) do
    state.lines
    |> Enum.map(fn {models, line} ->
      find_in_line(line, look_until_free(state, models, now), now)
    end)
    |> Enum.reject(&is_nil/1)
    |> Enum.min_by(fn {arrival, _request} -> arrival end, fn -> nil end)
  end

  defp find_in_line(line, looks, now) do
    case Enum.sort(for {:free, _model, wait, _state} <- looks, do: wait) do
      [] -> nil
      [0 | _waits] -> Line.oldest(line)
      [wait | _waits] -> Line.find_oldest(line, now + wait)
    end
  end

  defp send_on(state, request, now) do
    {model, admission, admitted} = admit(state, request.models, remaining(request, now), now)
    admission = Map.merge(admission, %{ref: request.ref, queued: now - request.since})

    left =
      admitted
      |> leave(request.ref)
      |> take(request, model)

    {{request, {:go, model, admission}}, left}
  end

  defp expire(state, now) do
    expired =
      Enum.flat_map(state.lines, fn {models, line} ->
        looks = look_until_free(state, models, now)
        Line.list_due(line, now + least_wait(looks))
      end)

    left = Enum.reduce(expired, state, &leave(&2, &1.ref))
    {Enum.map(expired, &{&1, :unavailable}), left}
  end

  @doc """
  Returns the milliseconds until a waiting call could go without a slot freeing, or reaches its
  deadline. `nil` when none waits.
  """
  @spec wake(t(), integer()) :: non_neg_integer() | nil
  def wake(state, now) do
    state.lines
    |> Enum.map(fn {models, line} ->
      wake_line(line, look_until_free(state, models, now), now)
    end)
    |> Enum.min(fn -> nil end)
  end

  defp wake_line(line, looks, now) do
    left = max(Line.earliest_deadline(line) - now, 0)

    if left < least_wait(looks) or find_in_line(line, looks, now) != nil,
      do: 0,
      else: Enum.min([left | list_waits(looks)])
  end

  @doc "Frees the slot `ref` holds, or drops `ref` from its line."
  @spec release(t(), reference()) :: t()
  def release(state, ref) do
    case Map.pop(state.holders, ref) do
      {nil, _holders} ->
        drop(state, ref)

      {model, holders} ->
        in_flight =
          case Map.fetch!(state.in_flight, model) do
            1 -> Map.delete(state.in_flight, model)
            count -> Map.put(state.in_flight, model, count - 1)
          end

        %{state | holders: holders, in_flight: in_flight}
    end
  end

  defp drop(state, ref), do: if(is_map_key(state.places, ref), do: leave(state, ref), else: state)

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

    {:free, model, hold, state} =
      Enum.find(looks, &match?({:free, _model, 0, _state}, &1)) ||
        Enum.find(looks, &match?({:free, _model, wait, _state} when wait <= remaining, &1))

    {model, %{hold: hold, full: full(looks, model)}, state}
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

  defp least_wait(looks) do
    if Enum.any?(looks, &match?({:full, _model}, &1)), do: 1, else: find_soonest(looks)
  end

  defp find_soonest(looks) do
    looks
    |> list_waits()
    |> Enum.min()
  end

  defp list_waits(looks) do
    Enum.flat_map(looks, fn
      {:open, wait} -> [wait]
      {:free, _model, wait, _state} -> [wait]
      {:full, _model} -> []
    end)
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

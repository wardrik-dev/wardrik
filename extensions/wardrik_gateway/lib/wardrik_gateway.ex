defmodule WardrikGateway do
  @moduledoc """
  Keeps agents working when a model provider is slow, down or refusing calls. When a model fails,
  the call goes to another model that you name. When many agents call at once, calls wait for
  their turn instead of failing.

  It does for model calls what a connection pool and a circuit breaker do for a web app's other
  services. Use it in production, where many agents share one account's limits.

  Start `WardrikGateway` beside your runtime, and add it to `:middleware`, which is the code that
  runs around every model call:

      children = [
        {WardrikGateway,
         name: MyApp.Gateway,
         fallbacks: %{"anthropic:claude-sonnet-4-5" => ["openai:gpt-5", "zai:glm-5.1"]},
         max_concurrency: %{"anthropic:claude-sonnet-4-5" => 20, "zai:glm-5.1" => 5},
         limits: %{"anthropic" => [requests_per_minute: 4000, tokens_per_minute: 400_000]}},
        {MyApp.AgentRuntime, middleware: [{WardrikGateway, MyApp.Gateway}]}
      ]

  If you use `WardrikCore` without Wardrik, put the same entry in the agent's `:middleware`. The
  gateway decides where each call goes:

    * A model with an open breaker is skipped. The call goes to the next model in `fallbacks`.
    * A call to a model at its `max_concurrency`, or to a provider at `max_per_provider`, goes to
      the next model in `fallbacks` at once.
    * A call to a provider at its limit goes to the next model whose provider has room. With none,
      it's delayed until the provider has capacity.
    * A call that no model can take waits. A freed slot goes to the oldest waiting call it fits.
    * A 429 delays calls to that provider for its `Retry-After`, or one second. It also counts
      towards the model's breaker, so a model that always answers 429, such as one the account
      can't use, is skipped like a failing one.
    * A 5xx, a 529 or a timeout counts towards the model's breaker. The call goes to the next
      model.
    * After a fallback, the rest of the turn uses the fallback.
    * A call is delayed at most `:wait`. Then `WardrikCore.Retry` applies.

  ## Options

  #{NimbleOptions.docs(NimbleOptions.new!(name: [type: :atom, required: true, doc: "The gateway's name."]))}
  #{NimbleOptions.docs(WardrikGateway.Settings.schema([]))}

  ## Telemetry

    * `[:wardrik_gateway, :failover]` - `from`, `to`, `reason` and `agent_id`.
    * `[:wardrik_gateway, :overflow]` - `from`, a full model a call skipped, `to` and `agent_id`.
    * `[:wardrik_gateway, :limited]` - measures `wait`, the milliseconds a call waited for a free
      slot or for room at its provider, with `model` and `agent_id`.
    * `[:wardrik_gateway, :breaker_opened]` and `[:wardrik_gateway, :breaker_closed]` - `model`.
  """

  @behaviour Wardrik.Middleware

  use GenServer

  alias Wardrik.Context
  alias WardrikGateway.Settings
  alias WardrikGateway.State

  @doc "Starts a gateway registered as `:name`."
  @spec start_link(keyword()) :: GenServer.on_start()
  def start_link(opts) do
    {name, opts} = Keyword.pop!(opts, :name)
    GenServer.start_link(__MODULE__, Settings.new!(opts), name: name)
  end

  @doc """
  Returns the schema of the settings `start_link/1` and `configure/2` take, but `:name`. The settings
  can name `endpoints` as models.
  """
  @spec schema([String.t()]) :: NimbleOptions.t()
  def schema(endpoints \\ []), do: Settings.schema(endpoints)

  @doc """
  Replaces the settings at runtime. Breaker and limit counts, and calls in flight and waiting, are
  kept.

      WardrikGateway.configure(MyApp.Gateway, limits: %{"anthropic" => [requests_per_minute: 2000]})
  """
  @spec configure(GenServer.server(), keyword()) :: :ok
  def configure(gateway, opts), do: GenServer.call(gateway, {:configure, Settings.new!(opts)})

  @impl Wardrik.Middleware
  def call(%Context{step: :generate} = context, next, gateway) do
    gateway
    |> GenServer.call({:admit, context.model}, :infinity)
    |> handle_answer(context, next, gateway, nil)
  end

  def call(context, next, _gateway), do: next.(context)

  defp handle_answer({:go, model, admission}, context, next, gateway, _failed) do
    overflow(context, admission.full, model)
    hold(context, model, admission)
    result = next.(%{context | model: model})

    answer(
      result,
      %{context: context, next: next, gateway: gateway, ref: admission.ref},
      admission.models,
      admission.deadline,
      model
    )
  end

  defp handle_answer({:unavailable, models}, _context, _next, _gateway, failed),
    do: {:error, failed || %WardrikGateway.Unavailable{models: models}}

  defp overflow(context, full, model) do
    for from <- full do
      :telemetry.execute([:wardrik_gateway, :overflow], %{}, %{
        from: from,
        to: model,
        agent_id: context.agent_id
      })
    end
  end

  defp hold(_context, _model, %{hold: 0, queued: 0}), do: :ok

  defp hold(context, model, admission) do
    :telemetry.execute(
      [:wardrik_gateway, :limited],
      %{wait: admission.queued + admission.hold},
      %{
        model: model,
        agent_id: context.agent_id
      }
    )

    Process.sleep(admission.hold)
  end

  defp answer({:ok, context} = answer, call, _models, _deadline, model) do
    report(call, model, {:ok, tokens(context.response)})
    answer
  end

  defp answer({:error, reason} = error, call, models, deadline, model) do
    outcome = outcome(reason)
    report(call, model, outcome)

    case {outcome, after_model(models, model)} do
      {:hopeless, _rest} ->
        error

      {_outcome, []} ->
        error

      {_outcome, [next_model | _more] = rest} ->
        failover(call, rest, deadline, reason, model, next_model)
    end
  end

  defp answer(parked, call, _models, _deadline, model) do
    report(call, model, :parked)
    parked
  end

  defp failover(call, rest, deadline, reason, model, next_model) do
    :telemetry.execute([:wardrik_gateway, :failover], %{}, %{
      from: model,
      to: next_model,
      reason: reason,
      agent_id: call.context.agent_id
    })

    call.gateway
    |> GenServer.call({:admit, rest, deadline}, :infinity)
    |> handle_answer(call.context, call.next, call.gateway, reason)
  end

  defp after_model(models, model) do
    models
    |> Enum.drop_while(&(&1 != model))
    |> tl()
  end

  defp outcome(%{status: 429} = reason), do: {:limited, retry_after(reason)}
  defp outcome(reason), do: if(WardrikCore.Retry.transient?(reason), do: :failed, else: :hopeless)

  # Mint gives headers as a list of pairs, Req as a map of lists. A second unless they say.
  defp retry_after(%{headers: headers}) when is_list(headers) or is_map(headers) do
    Enum.find_value(headers, :timer.seconds(1), fn
      {"retry-after", [value | _rest]} -> seconds(value)
      {"retry-after", value} when is_binary(value) -> seconds(value)
      _header -> nil
    end)
  end

  defp retry_after(_reason), do: :timer.seconds(1)

  defp seconds(value) do
    case Integer.parse(value) do
      {seconds, ""} when seconds >= 0 -> :timer.seconds(seconds)
      _date -> nil
    end
  end

  defp tokens(%ReqLLM.Response{} = response) do
    usage = ReqLLM.Response.usage(response) || %{}
    Map.get(usage, :input_tokens, 0) + Map.get(usage, :output_tokens, 0)
  end

  defp tokens(_response), do: 0

  # Frees the call's slot as well, before a failover asks for the next model's.
  defp report(call, model, outcome),
    do: GenServer.cast(call.gateway, {:report, call.ref, model, outcome})

  defp now, do: System.monotonic_time(:millisecond)

  # The gateway's state, and the timer that wakes it for the queue.
  @impl GenServer
  def init(settings), do: {:ok, {State.new(settings), nil}}

  @impl GenServer
  def handle_call({:admit, model}, caller, {state, _timer} = gateway) do
    {models, wait} = State.plan(state, model)
    {:noreply, admit(gateway, caller, models, now() + wait)}
  end

  def handle_call({:admit, models, deadline}, caller, gateway),
    do: {:noreply, admit(gateway, caller, models, deadline)}

  def handle_call({:configure, settings}, _from, {state, timer}) do
    served =
      state
      |> State.configure(settings)
      |> serve(timer)

    {:reply, :ok, served}
  end

  @impl GenServer
  def handle_cast({:report, ref, model, outcome}, {state, timer}) do
    Process.demonitor(ref, [:flush])
    released = State.release(state, ref)
    {events, state} = State.report(released, model, outcome, now())
    for {event, metadata} <- events, do: :telemetry.execute(event, %{}, metadata)
    {:noreply, serve(state, timer)}
  end

  @impl GenServer
  def handle_info({:DOWN, ref, :process, _pid, _reason}, {state, timer}) do
    served =
      state
      |> State.release(ref)
      |> serve(timer)

    {:noreply, served}
  end

  def handle_info(:wake, {state, timer}), do: {:noreply, serve(state, timer)}

  defp admit({state, timer}, {pid, _tag} = caller, models, deadline) do
    request = %{ref: Process.monitor(pid), caller: caller, models: models, deadline: deadline}

    state
    |> State.request(request, now())
    |> send_answers(timer)
  end

  defp serve(state, timer) do
    state
    |> State.serve(now())
    |> send_answers(timer)
  end

  defp send_answers({answers, state}, timer) do
    Enum.each(answers, &send_answer/1)
    {state, rearm(timer, State.wake(state, now()))}
  end

  defp send_answer({request, {:go, model, admission}}) do
    admission = Map.merge(admission, Map.take(request, [:models, :deadline]))
    GenServer.reply(request.caller, {:go, model, admission})
  end

  defp send_answer({request, :unavailable}) do
    Process.demonitor(request.ref, [:flush])
    GenServer.reply(request.caller, {:unavailable, request.models})
  end

  defp rearm(nil, wake), do: arm(wake)

  defp rearm(timer, wake) do
    Process.cancel_timer(timer)
    arm(wake)
  end

  defp arm(nil), do: nil
  defp arm(wake), do: Process.send_after(self(), :wake, wake)
end

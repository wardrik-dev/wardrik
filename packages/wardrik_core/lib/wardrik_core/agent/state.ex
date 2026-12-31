defmodule WardrikCore.Agent.State do
  @moduledoc false

  alias WardrikCore.Agent.Stored

  require Logger

  @type t() :: %__MODULE__{}
  @type split :: %{
          required(:history) => non_neg_integer(),
          required(:added) => [ReqLLM.Message.t()],
          optional(atom()) => term()
        }
  @type state :: :idle | :due | :running | :waiting

  @remembered 100

  defstruct [
    :agent_id,
    :conversation,
    :model,
    :context,
    :task,
    :started_at,
    :turn_kind,
    :span,
    :parked,
    :expiry,
    :idle_timer,
    :sleeping,
    :checkpoint,
    :deferred,
    :unreadable,
    :configure,
    state: :idle,
    keep_reasoning: false,
    idle_timeout: :infinity,
    sleep: {WardrikCore.Sleep, []},
    messages: [],
    pending_messages: [],
    in_flight: [],
    asked: [],
    calls: %{},
    answered: [],
    answers: []
  ]

  @doc """
  Splits off the messages the next turn answers: those in a row from the same principal. A message
  with a direct call is a turn of its own.
  """
  @spec next_batch([ReqLLM.Message.t()]) :: {[ReqLLM.Message.t()], [ReqLLM.Message.t()]}
  def next_batch([%ReqLLM.Message{metadata: %{call: _call}} = first | rest]), do: {[first], rest}

  def next_batch([first | _messages] = pending),
    do: Enum.split_while(pending, fn message -> joins?(message, first) end)

  defp joins?(%ReqLLM.Message{metadata: %{call: _call}}, _first), do: false
  defp joins?(message, first), do: same_principal?(message, first)

  defp same_principal?(message, other), do: principal_id(message) == principal_id(other)

  defp principal_id(message), do: id(principal(message))

  defp id(%Wardrik.Principal{id: id}), do: id
  defp id(nil), do: nil

  defp principal(%ReqLLM.Message{metadata: metadata}), do: Map.get(metadata || %{}, :principal)

  @spec new(keyword()) :: t()
  def new(opts) do
    endpoints = endpoints(opts[:context])
    opts = Keyword.update!(opts, :model, &canonical_spec!(&1, endpoints))

    struct!(__MODULE__, opts)
  end

  defp endpoints(%Wardrik.Context{endpoints: endpoints}), do: endpoints
  defp endpoints(nil), do: %{}

  @doc "Adds a message to the queue, and remembers its ID. It remembers the last #{@remembered}."
  @spec queue(t(), ReqLLM.Message.t()) :: t()
  def queue(%__MODULE__{} = state, %{metadata: %{id: id}} = message),
    do: %{
      state
      | pending_messages: state.pending_messages ++ [message],
        asked: Enum.take([id | state.asked], @remembered)
    }

  @doc "Takes the next batch off the queue and keeps it as the messages in flight."
  @spec take_batch(t()) :: {[ReqLLM.Message.t()], t()}
  def take_batch(%__MODULE__{} = state) do
    {batch, rest} = next_batch(state.pending_messages)
    {batch, %{state | in_flight: batch, pending_messages: rest}}
  end

  @doc """
  Replaces the model or settings, from the next turn. An agent loaded without them is configured
  by them, and reads what it kept in its middleware's formats.
  """
  @spec configure(t(), keyword()) :: t()
  def configure(%__MODULE__{unreadable: {_reason, _json}} = state, _opts), do: state

  def configure(%__MODULE__{} = state, opts) do
    {model, settings} = Keyword.pop(opts, :model, state.model)
    {keep_reasoning, settings} = Keyword.pop(settings, :keep_reasoning, state.keep_reasoning)
    {idle_timeout, settings} = Keyword.pop(settings, :idle_timeout, state.idle_timeout)
    {sleep, settings} = Keyword.pop(settings, :sleep, state.sleep)

    Stored.resolve(%{
      state
      | model: model,
        keep_reasoning: keep_reasoning,
        idle_timeout: idle_timeout,
        sleep: sleep,
        context: handle_configure(state, settings)
    })
  end

  defp handle_configure(%__MODULE__{context: nil} = state, settings),
    do:
      Wardrik.Context.new(
        [agent_id: state.agent_id, conversation: state.conversation] ++ settings
      )

  defp handle_configure(%__MODULE__{context: context}, settings), do: struct!(context, settings)

  @doc "Returns why what the agent kept can't be read, or `nil`."
  @spec unreadable(t()) :: String.t() | nil
  def unreadable(%__MODULE__{unreadable: {reason, _json}}), do: reason
  def unreadable(%__MODULE__{}), do: nil

  @doc "Returns whether the agent can run turns: it's configured, and what it kept was read."
  @spec ready?(t()) :: boolean()
  def ready?(%__MODULE__{context: context, deferred: deferred, unreadable: unreadable}),
    do: context != nil and deferred == nil and unreadable == nil

  @doc "Marks a turn running in `task`."
  @spec running(t(), Task.t(), atom(), WardrikCore.Span.t()) :: t()
  def running(%__MODULE__{} = state, task, kind, span),
    do: %{
      state
      | state: :running,
        task: task,
        calls: %{},
        turn_kind: kind,
        span: span,
        started_at: System.monotonic_time()
    }

  @doc """
  Returns what the agent waits on, or `nil`. While a resumed turn runs, that's the parked calls
  not yet answered.
  """
  @spec waiting(t()) :: term() | nil
  def waiting(%__MODULE__{state: :waiting, parked: parked}), do: parked.reason

  def waiting(%__MODULE__{state: :running, parked: %{reason: {:tool_calls, results}}} = state),
    do:
      {:tool_calls,
       for(
         {call, {:park, _reason}} = result <- results,
         call.id not in state.answered,
         do: result
       )}

  def waiting(%__MODULE__{}), do: nil

  @doc """
  Returns an answer that rejects, with `reason`, each call the parked turn waits on: its tool
  calls by ID, or `"model"` for a turn parked on a model call.
  """
  @spec reject_waiting(t(), String.t()) :: map()
  def reject_waiting(%__MODULE__{parked: %{reason: {:tool_calls, results}}}, reason),
    do: for({call, {:park, _reason}} <- results, into: %{}, do: {call.id, {:deny, reason}})

  def reject_waiting(%__MODULE__{parked: %{}}, reason), do: %{"model" => {:deny, reason}}

  @doc "Notes the calls answered, by `input` and the answers kept, when the turn it resumes starts."
  @spec note_answered(t(), term()) :: t()
  def note_answered(%__MODULE__{} = state, input),
    do: %{
      state
      | answered: Enum.flat_map([input | Enum.map(state.answers, &elem(&1, 0))], &ids/1)
    }

  defp ids(input) when is_map(input), do: Map.keys(input)
  defp ids(_input), do: []

  @doc "Keeps answers to calls the running turn will park on again, to resume it with then."
  @spec answer_later(t(), map(), map()) :: t()
  def answer_later(%__MODULE__{} = state, input, metadata),
    do: %{
      state
      | answered: state.answered ++ Map.keys(input),
        answers: state.answers ++ [{input, metadata}]
    }

  @doc """
  Keeps a running turn's checkpoint, and the private data it saved. Of the turn's messages, it
  keeps only those the agent doesn't already hold. See `split_messages/2`.
  """
  @spec put_checkpoint(t(), map()) :: t()
  def put_checkpoint(%__MODULE__{} = state, checkpoint) do
    state = keep_private(state, checkpoint.private)
    {messages, checkpoint} = Map.pop!(checkpoint, :messages)

    checkpoint =
      state
      |> split_messages(messages)
      |> Map.merge(checkpoint)
      |> Map.put(:private, state.context.private)

    %{state | checkpoint: checkpoint, parked: nil}
  end

  @doc """
  Makes the parked turn's checkpoint, to save before a person's answer resumes the turn. Each call
  keeps what it waits on, so a turn lost before a call runs waits on the same answer again.
  """
  @spec reopen_turn(t()) :: t()
  def reopen_turn(%__MODULE__{parked: parked} = state) do
    batch = split_results(parked.reason)

    checkpoint =
      parked
      |> Map.take([:history, :added, :metadata, :span, :measurements])
      |> Map.merge(%{rounds: state.context.max_rounds, private: state.context.private})
      |> Map.merge(batch)

    %{state | checkpoint: checkpoint}
  end

  defp split_results({:tool_calls, results}),
    do: %{
      calls: Enum.map(results, fn {call, _outcome} -> call end),
      results: Map.new(results, fn {call, outcome} -> {call.id, outcome} end)
    }

  defp split_results(_reason), do: %{calls: [], results: %{}}

  @doc """
  Notes that a call that waited on a person is about to run its tool, so a turn lost after this can't
  know whether the call ran.

  1. With `:repeat`, the call's tool is safe to repeat, so the lost turn runs the call again.
  2. With `:ask`, the lost turn asks a person whether to run the call again.
  """
  @spec note_running(t(), String.t(), :repeat | :ask) :: t()
  def note_running(%__MODULE__{checkpoint: %{} = checkpoint} = state, call_id, :repeat) do
    results = Map.delete(checkpoint.results, call_id)
    %{state | checkpoint: %{checkpoint | results: results}}
  end

  def note_running(%__MODULE__{checkpoint: %{} = checkpoint} = state, call_id, :ask) do
    checkpoint = put_in(checkpoint.results[call_id], {:park, :in_doubt})
    %{state | checkpoint: checkpoint}
  end

  @doc """
  Returns what a resumed turn that stops now waits on, or `nil` if no person has to answer.
  """
  @spec find_reason(t()) :: term() | nil
  def find_reason(%__MODULE__{
        parked: %{reason: {:tool_calls, results}},
        checkpoint: checkpoint
      }) do
    results =
      Enum.map(results, fn {call, outcome} ->
        {call, Map.get(checkpoint.results, call.id, outcome)}
      end)

    if Enum.any?(results, &match?({_call, {:park, _reason}}, &1)), do: {:tool_calls, results}
  end

  def find_reason(%__MODULE__{parked: %{reason: reason}}), do: reason

  @doc """
  Keeps the result of a call that the running turn finished, and adds what the call measured, so that
  a turn lost after this doesn't run the call again.
  """
  @spec put_result(t(), String.t(), {:ok | :error, term()}, map()) :: t()
  def put_result(%__MODULE__{checkpoint: %{} = checkpoint} = state, call_id, outcome, measured) do
    checkpoint =
      checkpoint
      |> put_in([:results, call_id], outcome)
      |> add_measured(measured)

    %{state | checkpoint: checkpoint}
  end

  defp add_measured(kept, measured) do
    update_in(kept.measurements, fn measurements ->
      Map.merge(measurements, measured, fn _key, before, amount -> before + amount end)
    end)
  end

  @doc """
  Splits a turn's messages into `history`, how many of the messages the turn started from it still
  begins with, and `added`, the rest. A turn starts from the agent's messages and the messages in
  flight, and the agent holds them until the turn ends, so a checkpoint or a parked turn keeps only
  `added`. If compaction replaced older messages while the turn ran, `history` is the number of
  messages before the first one it replaced.
  """
  @spec split_messages(t(), [ReqLLM.Message.t()]) :: split()
  def split_messages(%__MODULE__{} = state, messages) do
    history = count_shared(state.messages ++ state.in_flight, messages, 0)
    %{history: history, added: Enum.drop(messages, history)}
  end

  @doc "Returns a turn's messages from what `split_messages/2` returned."
  @spec join_messages(t(), split()) :: [ReqLLM.Message.t()]
  def join_messages(%__MODULE__{} = state, %{history: history, added: added}) do
    started = state.messages ++ state.in_flight
    Enum.take(started, history) ++ added
  end

  defp count_shared([message | started], [message | messages], count),
    do: count_shared(started, messages, count + 1)

  defp count_shared(_started, _messages, count), do: count

  @doc """
  Returns when the parked turn stops waiting on a person: `approval_timeout` after it parked. It's
  `nil` while the agent waits on nobody, or waits for as long as it takes.
  """
  @spec expires_at(t()) :: DateTime.t() | nil
  def expires_at(%__MODULE__{
        state: :waiting,
        parked: %{at: at},
        context: %{approval_timeout: ms}
      })
      when is_integer(ms),
      do: DateTime.add(at, ms, :millisecond)

  def expires_at(%__MODULE__{}), do: nil

  @doc "Takes what a turn ended with: answered, parked, or failed."
  @spec finish_turn(t(), Wardrik.Middleware.result()) :: t()
  def finish_turn(%__MODULE__{} = state, {:ok, context}),
    do: %{
      keep_private(state, context.private)
      | state: :idle,
        task: nil,
        parked: nil,
        checkpoint: nil,
        in_flight: [],
        messages: forget_reasoning(context.messages, state),
        answered: [],
        answers: []
    }

  def finish_turn(%__MODULE__{} = state, {:park, reason, context}) do
    parked =
      state
      |> split_messages(context.messages)
      |> Map.merge(%{
        reason: reason,
        at: DateTime.utc_now(),
        metadata: context.metadata,
        span: context.span,
        measurements: context.measurements
      })

    %{
      keep_private(state, context.private)
      | state: :waiting,
        task: nil,
        checkpoint: nil,
        answered: [],
        parked: parked
    }
  end

  def finish_turn(%__MODULE__{} = state, {:error, _reason}), do: drop_turn(state)

  defp forget_reasoning(messages, %__MODULE__{keep_reasoning: true}), do: messages

  defp forget_reasoning(messages, %__MODULE__{keep_reasoning: false}),
    do: Enum.map(messages, &WardrikCore.Reasoning.drop/1)

  @doc "Drops the turn, keeping the messages it was answering in the history."
  @spec drop_turn(t()) :: t()
  def drop_turn(%__MODULE__{} = state),
    do: %{
      state
      | state: :idle,
        task: nil,
        parked: nil,
        checkpoint: nil,
        in_flight: [],
        messages: state.messages ++ state.in_flight,
        answered: [],
        answers: []
    }

  # A value it couldn't save would stop every save after it, so it's dropped, and said so.
  defp keep_private(state, private) do
    {kept, dropped} = Stored.keepable(private)

    for key <- dropped,
        do:
          Logger.warning(
            "Agent #{state.agent_id} can't keep #{inspect(key)}'s private data: its key isn't a Wardrik.Format"
          )

    put_in(state.context.private, kept)
  end

  @doc "Dumps what survives a restart to JSON. See `WardrikCore.Agent.Stored`."
  @spec dump(t()) :: map()
  def dump(%__MODULE__{} = state), do: Stored.dump(state)

  @doc """
  Reads a kept state. It's configured again before it runs. See `configure/2`.

  A turn that comes back waiting counts its time from when it was loaded.
  """
  @spec load(term()) :: t()
  def load(json) do
    json
    |> Stored.load()
    |> start_clock()
  end

  defp start_clock(%__MODULE__{state: :waiting} = state),
    do: %{state | started_at: System.monotonic_time()}

  defp start_clock(state), do: state

  @doc false
  @spec canonical_prices!(%{optional(ReqLLM.model_input()) => WardrikCore.price()}) ::
          %{optional(String.t()) => WardrikCore.price()}
  def canonical_prices!(prices),
    do: Map.new(prices, fn {spec, price} -> {canonical_spec!(spec), price} end)

  @doc false
  @spec canonical_endpoints!(%{optional(String.t() | atom()) => WardrikCore.endpoint()}) ::
          %{optional(String.t()) => WardrikCore.endpoint()}
  def canonical_endpoints!(endpoints),
    do: Map.new(endpoints, fn {name, endpoint} -> {to_string(name), endpoint!(endpoint)} end)

  @endpoint NimbleOptions.new!(
              model: [type: :string, required: true],
              base_url: [type: :string, required: true],
              key: [type: :string]
            )

  defp endpoint!(endpoint) do
    endpoint
    |> NimbleOptions.validate!(@endpoint)
    |> Keyword.update!(:model, &canonical_spec!/1)
  end

  @doc false
  @spec canonical_spec!(ReqLLM.model_input(), map()) :: String.t()
  def canonical_spec!(spec, endpoints \\ %{})

  def canonical_spec!(name, endpoints) when is_map_key(endpoints, name), do: name

  def canonical_spec!(spec, _endpoints) do
    case ReqLLM.model(spec) do
      {:ok, model} -> LLMDB.Model.spec(model)
      {:error, reason} -> raise ArgumentError, "Invalid model: #{inspect(reason)}"
    end
  end
end

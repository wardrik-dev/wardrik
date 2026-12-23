defmodule Wardrik.Context do
  @moduledoc """
  The state passed through a turn's middleware.

  `step` is `:turn`, `:generate` (a model call), `{:tool_call, call}`, or `{:step, name}` for your
  own. Middleware reads and changes the rest, such as `messages`, `response` and `attributes`.
  `{:evaluate, model}` is a `WardrikCore.evaluate/2` call's span, which runs no middleware.
  """
  use WardrikCore.Private

  @type step ::
          :turn
          | :generate
          | {:tool_call, Wardrik.ToolCall.t()}
          | {:step, String.t()}
          | {:evaluate, String.t()}
  @type entry :: module() | {module(), term()}

  @type t() :: %__MODULE__{
          agent_id: String.t(),
          conversation: String.t() | nil,
          model: LLMDB.Model.t() | String.t(),
          step: step() | nil,
          messages: [ReqLLM.Message.t()],
          instructions: String.t() | nil,
          response: ReqLLM.Response.t() | {:ok, term()} | {:error, term()} | nil,
          capabilities: [entry()],
          credentials: entry() | nil,
          keys: entry() | nil,
          events: entry() | nil,
          tools: [Wardrik.Tool.t()],
          middleware: [entry()],
          max_rounds: pos_integer() | :infinity,
          retries: WardrikCore.Retry.t(),
          model_options: keyword(),
          principal: Wardrik.Principal.t() | nil,
          timeout: timeout(),
          approval_timeout: timeout(),
          resume: Wardrik.Resume.t() | nil,
          checkpoint: (map() -> :ok) | nil,
          call_started: (String.t() -> :ok) | nil,
          on_chunk: [(ReqLLM.StreamChunk.t() -> any())],
          private: map(),
          metadata: map(),
          span: WardrikCore.Span.t() | nil,
          attributes: map(),
          measurements: %{optional(term()) => number()},
          prices: %{optional(String.t()) => WardrikCore.price()},
          endpoints: %{optional(String.t()) => WardrikCore.endpoint()},
          subagent: String.t() | nil
        }

  defstruct [
    :agent_id,
    :conversation,
    :model,
    :step,
    :response,
    :span,
    :resume,
    :checkpoint,
    :call_started,
    :principal,
    :credentials,
    :keys,
    :events,
    :instructions,
    messages: [],
    capabilities: [],
    tools: [],
    middleware: [],
    max_rounds: 25,
    retries: [],
    model_options: [],
    timeout: :infinity,
    approval_timeout: :infinity,
    on_chunk: [],
    private: %{},
    metadata: %{},
    attributes: %{},
    measurements: %{},
    prices: %{},
    endpoints: %{},
    subagent: nil
  ]

  @spec new(keyword()) :: t()
  def new(opts) do
    struct!(__MODULE__, opts)
  end

  @model_defaults [receive_timeout: 300_000, stream_idle_timeout: 300_000]

  # ReqLLM would otherwise send the provider's key from its config or the environment.
  @no_key "none"

  @doc """
  Returns the model spec a call to `model` goes to: an endpoint's model, or `model` itself.

      Wardrik.Context.spec(context, "local")
      #=> "vllm:LFM3-1.7B"
  """
  @spec spec(t(), LLMDB.Model.t() | String.t()) :: LLMDB.Model.t() | String.t()
  def spec(%__MODULE__{endpoints: endpoints}, model) when is_map_key(endpoints, model),
    do: endpoints[model][:model]

  def spec(%__MODULE__{}, model), do: model

  @doc """
  Returns what a call to `model` takes: the agent's `model_options` over the defaults, and the
  model's API key. An endpoint's call also takes its `base_url`, and only its own key.

      Wardrik.Context.model_options(context, "anthropic:claude-haiku-4-5")
      #=> [receive_timeout: 300_000, stream_idle_timeout: 300_000, api_key: "sk-..."]
  """
  @spec model_options(t(), LLMDB.Model.t() | String.t()) :: keyword()
  def model_options(%__MODULE__{endpoints: endpoints} = context, model)
      when is_map_key(endpoints, model) do
    endpoint = endpoints[model]
    key = endpoint_key(context, endpoint[:key])

    context
    |> options()
    |> Keyword.merge(base_url: endpoint[:base_url], api_key: key)
  end

  def model_options(%__MODULE__{} = context, model),
    do: options(context) ++ Wardrik.Keys.model_options(context, model)

  defp options(context), do: Keyword.merge(@model_defaults, context.model_options)

  defp endpoint_key(_context, nil), do: @no_key

  defp endpoint_key(context, name) do
    case Wardrik.Keys.fetch(context, name) do
      {:ok, key} -> key
      {:error, _none} -> @no_key
    end
  end

  @doc "Runs `fun` through the context's middleware. The first in the list runs outermost."
  @spec run(t(), Wardrik.Middleware.next()) :: Wardrik.Middleware.result()
  def run(%__MODULE__{middleware: middleware} = context, fun) do
    middleware
    |> Enum.reverse()
    |> Enum.reduce(fun, fn entry, next ->
      {module, opts} = entry(entry)
      &module.call(&1, next, opts)
    end)
    |> then(& &1.(context))
  end

  @doc """
  Sets an attribute on the current step, like an OpenTelemetry span attribute.

      Context.attribute(context, "gen_ai.tool.name", call.name)

  Use OpenTelemetry's names, or your own prefix.
  """
  @spec attribute(t(), String.t() | atom(), term()) :: t()
  def attribute(%__MODULE__{attributes: attributes} = context, key, value),
    do: %{context | attributes: Map.put(attributes, key, value)}

  @doc """
  Adds `amount` to the measurement `key`, such as tokens or dollars spent.

      Context.measure(context, :usd, 0.01)

  Measurements add up over the turn. Every model call measures `input_tokens`, `output_tokens`, and
  `usd` if the model has a price, or else counts `unpriced_calls`.
  """
  @spec measure(t(), term(), number()) :: t()
  def measure(%__MODULE__{measurements: measurements} = context, key, amount),
    do: %{context | measurements: Map.update(measurements, key, amount, &(&1 + amount))}

  @doc "Adds each of `measurements`."
  @spec measure(t(), map()) :: t()
  def measure(%__MODULE__{} = context, measurements) do
    Enum.reduce(measurements, context, fn {key, amount}, context ->
      measure(context, key, amount)
    end)
  end

  @reported %{
    input_tokens: :reported_input_tokens,
    output_tokens: :reported_output_tokens,
    usd: :reported_usd
  }

  @doc """
  Adds each of `measurements` that an event of their own already reports, such as those
  `WardrikCore.evaluate/2` returns.

      context = Wardrik.Context.add_reported(context, measurements)

  Budgets and spending count them. The step's own event leaves them out, so nothing that sums
  events counts them twice.
  """
  @spec add_reported(t(), map()) :: t()
  def add_reported(%__MODULE__{} = context, measurements) do
    already = for {key, as} <- @reported, amount = measurements[key], into: %{}, do: {as, amount}
    measure(context, Map.merge(measurements, already))
  end

  @doc "Returns `measurements` less what an event of their own already reports. See `add_reported/2`."
  @spec drop_reported(map()) :: map()
  def drop_reported(measurements) do
    Enum.reduce(@reported, measurements, fn {key, as}, left ->
      case Map.pop(left, as) do
        {nil, left} -> left
        {amount, left} -> Map.update(left, key, -amount, &(&1 - amount))
      end
    end)
  end

  @doc """
  Returns who the turn acts for: the sender of the latest message, or else the agent's own
  `principal`, or `nil`.
  """
  @spec acting_for(t()) :: Wardrik.Principal.t() | nil
  def acting_for(%__MODULE__{messages: messages, principal: principal}) do
    messages
    |> Enum.reverse()
    |> Enum.find(fn message -> message.role == :user end)
    |> ask_by(principal)
  end

  defp ask_by(%{metadata: %{principal: %Wardrik.Principal{} = asked}}, _agent), do: asked
  defp ask_by(_message, agent), do: agent

  @doc """
  Returns the labels in the turn's messages, or in `messages`, sorted and unique.

  `"outside"` marks content nobody on the agent's side wrote, such as a web page. A label stays
  until the history is cleared.
  """
  @spec labels(t() | [ReqLLM.Message.t()]) :: [String.t()]
  def labels(%__MODULE__{messages: messages}), do: labels(messages)

  def labels(messages) when is_list(messages) do
    messages
    |> Enum.flat_map(&message_labels/1)
    |> Enum.uniq()
    |> Enum.sort()
  end

  defp message_labels(%{metadata: %{labels: labels}}), do: labels
  defp message_labels(_message), do: []

  @doc "Returns the tool `call` names, or `nil`."
  @spec tool(t(), Wardrik.ToolCall.t()) :: Wardrik.Tool.t() | nil
  def tool(%__MODULE__{tools: tools}, %Wardrik.ToolCall{name: name}),
    do: Enum.find(tools, &(&1.name == name))

  @doc """
  Returns the tool call that the turn's newest message names in its `:call` metadata, or `nil`.
  The turn runs such a call itself, without the model. See `WardrikCore.ask/3`.
  """
  @spec direct_call(t()) :: Wardrik.ToolCall.t() | nil
  def direct_call(%__MODULE__{messages: messages}) do
    messages
    |> Enum.reverse()
    |> Enum.find(&(&1.role == :user))
    |> read_call()
  end

  defp read_call(%{metadata: %{call: %{"name" => name} = call, id: id}}),
    do: %Wardrik.ToolCall{id: "call_" <> id, name: name, arguments: call["arguments"] || %{}}

  defp read_call(_message), do: nil

  @doc "Returns a capability or middleware entry as `{module, opts}`. A bare module gets `[]`."
  @spec entry(entry()) :: {module(), term()}
  def entry({module, opts}) when is_atom(module), do: {module, opts}
  def entry(module) when is_atom(module), do: {module, []}

  @doc """
  Runs `fun` through the middleware as `step`, in a span of its own.

      Context.run(context, {:step, "summarize"}, &summarize/1)
  """
  @spec run(t(), step(), Wardrik.Middleware.next()) :: Wardrik.Middleware.result()
  def run(%__MODULE__{} = context, step, fun) do
    outer = Map.take(context, [:step, :on_chunk, :span, :attributes])

    case WardrikCore.Telemetry.span(context, step, &run(&1, fun)) do
      {:ok, context} -> {:ok, Map.merge(context, outer)}
      {:park, reason, context} -> {:park, reason, Map.merge(context, outer)}
      {:error, reason} -> {:error, reason}
    end
  end
end

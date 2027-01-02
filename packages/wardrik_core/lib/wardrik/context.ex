defmodule Wardrik.Context do
  @moduledoc """
  Holds everything about the step that an agent is taking, and passes through its middleware.
  `Plug.Conn` does the same job for a web request.

  `step` is `:turn`, `:generate` (a model call), `{:tool_call, call}`, or `{:step, name}` for your
  own. Middleware reads and changes the rest, such as `messages`, `response` and `attributes`.
  `{:evaluate, model}` is a `WardrikCore.evaluate/2` call's span, which runs no middleware.
  """
  use WardrikCore.Private

  alias WardrikCore.Notes

  @type step ::
          :turn
          | :generate
          | {:tool_call, Wardrik.ToolCall.t()}
          | {:step, String.t()}
          | {:evaluate, String.t()}
  @type entry :: module() | {module(), term()}

  @typedoc """
  What `on_call` is told:

    1. A call started in a process.
    2. A call that waited on a person is about to run its tool. If the turn is lost after this, the
       call is run again with `:repeat`, or waits for a person with `:ask`.
    3. A call finished with an outcome and what it measured.
  """
  @type progress ::
          {:started, String.t(), pid()}
          | {:resumed, String.t(), :repeat | :ask}
          | {:finished, String.t(), {:ok | :error, term()}, map()}

  @type t() :: %__MODULE__{
          agent_id: String.t(),
          conversation: String.t() | nil,
          model: LLMDB.Model.t() | String.t(),
          step: step() | nil,
          messages: [ReqLLM.Message.t()],
          instructions: String.t() | nil,
          response:
            ReqLLM.Response.t() | {:ok, term()} | {:error, term()} | {:park, term()} | nil,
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
          on_call: (progress() -> :ok) | nil,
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
    :on_call,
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

  @prompt_caching %{anthropic: [anthropic_prompt_cache: true, anthropic_cache_messages: true]}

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

      Wardrik.Context.model_options(context, "openai:gpt-5-mini")
      #=> [receive_timeout: 300_000, stream_idle_timeout: 300_000, api_key: "sk-..."]

  Anthropic caches a prompt only when a call asks for caching, so a call to an Anthropic model asks
  for it. Anthropic then charges less for the instructions, tools and messages that the agent sent
  in the last five minutes, and more for the tokens that it stores. To turn prompt caching off, set
  `provider_options: [anthropic: [anthropic_prompt_cache: false]]` in the agent's `model_options`.
  A call to another provider's model fails with those options.
  """
  @spec model_options(t(), LLMDB.Model.t() | String.t()) :: keyword()
  def model_options(%__MODULE__{endpoints: endpoints} = context, model)
      when is_map_key(endpoints, model) do
    endpoint = endpoints[model]
    key = endpoint_key(context, endpoint[:key])

    context
    |> options(model)
    |> Keyword.merge(base_url: endpoint[:base_url], api_key: key)
  end

  def model_options(%__MODULE__{} = context, model),
    do: options(context, model) ++ Wardrik.Keys.model_options(context, model)

  defp options(context, model) do
    caching =
      context
      |> spec(model)
      |> list_caching_options()

    @model_defaults
    |> Keyword.merge(caching)
    |> Keyword.merge(context.model_options)
  end

  defp list_caching_options(spec) do
    case ReqLLM.model(spec) do
      {:ok, %{provider: provider}} -> Map.get(@prompt_caching, provider, [])
      {:error, _reason} -> []
    end
  end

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
  Sets an attribute on the current step.

      Context.attribute(context, "gen_ai.tool.name", call.name)

  Use OpenTelemetry's names, or your own prefix.
  """
  @spec attribute(t(), String.t() | atom(), term()) :: t()
  def attribute(%__MODULE__{attributes: attributes} = context, key, value),
    do: %{context | attributes: Map.put(attributes, key, value)}

  @doc """
  Shows the model `text` with the newest message, under `name`.

      Context.put_note(context, "weather", "It rains in Lisbon.")

  Use a note for what can change between turns, and `instructions` for what stays the same. The
  instructions come before the conversation, so a change to them makes the provider read the whole
  conversation again at the full price. A note comes after it. The model sees a note once, and again
  only when its text changes.

  Middleware puts notes in the `:turn` step. They stay with the messages that showed them, in the
  message's metadata under `:notes`, and aren't part of what the person wrote.
  """
  @spec put_note(t(), String.t(), String.t()) :: t()
  def put_note(%__MODULE__{messages: messages} = context, name, text),
    do: %{context | messages: Notes.place(messages, name, text)}

  @doc """
  Returns the newest text of each note that `messages` show, by name.

  Code that replaces messages, such as compaction, puts these in the `:notes` metadata of the message
  that stands for them, so that the model still has them.
  """
  @spec read_notes([ReqLLM.Message.t()]) :: %{optional(String.t()) => String.t()}
  def read_notes(messages), do: Notes.read(messages)

  @doc """
  Puts the tools of the context's capabilities in `tools`.

  A turn does this before its first model call. A context from `WardrikCore.context/1` has no tools
  until you do it.
  """
  @spec load_tools(t()) :: t()
  def load_tools(%__MODULE__{capabilities: capabilities} = context) do
    tools =
      Enum.flat_map(capabilities, fn capability ->
        {module, opts} = entry(capability)
        module.tools(context, opts)
      end)

    %{context | tools: tools}
  end

  @doc """
  Adds `amount` to the measurement `key`, such as tokens or dollars spent.

      Context.measure(context, :usd, 0.01)

  Measurements add up over the turn. Every model call measures `input_tokens`, `output_tokens`,
  `cache_read_tokens`, and `usd` if the model has a price, or else counts `unpriced_calls`.
  `input_tokens` is the whole prompt, and `cache_read_tokens` is the part of the prompt that the
  provider read from its cache.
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
    cache_read_tokens: :reported_cache_read_tokens,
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

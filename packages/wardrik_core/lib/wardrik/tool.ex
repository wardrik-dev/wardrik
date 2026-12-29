defmodule Wardrik.Tool do
  @moduledoc """
  A function in your app that an agent can call.

  The model never runs code. It answers with a tool's name and arguments, such as `order_status` with
  `order_id: "1042"`. Wardrik checks the arguments against the tool's schema, checks the agent's policy,
  calls `run`, and gives the result back to the model.

  A `Wardrik.Capability` holds an agent's tools. [Give the agent a tool](https://hexdocs.pm/wardrik/first-tool.html) writes
  a first one, and [Tools](tools.md) covers the rest.

      Wardrik.Tool.new!(
        name: "order_status",
        description: "Say where an order is.",
        schema: [order_id: [type: :string, required: true]],
        run: fn %{order_id: id}, _context -> {:ok, MyApp.Orders.status(id)} end,
        annotations: [read_only: true]
      )

  ## Return values

  `run` takes the checked arguments and the `Wardrik.Context`. It returns:

    * `{:ok, answer}` or `{:error, reason}`.
    * `{:ok, answer, context}` or `{:error, reason, context}`, such as with a cost measured.
    * `{:park, reason}` - waits for a person. The reason is a struct that `Wardrik.Middleware`
      describes, with an `interrupt` and a `message`.

  An answer can carry labels, such as `"outside"` for text from a stranger:

      {:ok, %ReqLLM.ToolResult{output: page, metadata: %{labels: ["outside"]}}}

  ## Annotations

    * `:read_only` - it changes nothing.
    * `:destructive` - what it changes can't be undone.
    * `:idempotent` - a call is safe to repeat.
    * `:open_world` - it reaches outside your systems, such as the web.
    * `:timeout` - how long a call may take, in milliseconds.
    * `:max_result_bytes` - the most bytes of an answer's text the model reads. 64 KiB unless
      set. A longer answer keeps its start and end, and the model is told how much was left out.
    * `:resources` - a function that returns what a call acts on, such as
      `fn args -> [args["path"]] end`.
    * `:labels` - labels every answer carries.

  A `read_only` or `idempotent` call is retried, and repeated after a crash. Any other call lost in
  a crash parks as `:in_doubt`. A tool raises `Wardrik.Tool.UnavailableError` when its call didn't
  run, and that call is retried whatever its annotations say.

  ## Names

  A tool's name can have more than 64 characters, or characters other than letters, digits, `_`
  and `-`. The model then sees a shortened name, and Wardrik uses the tool's own name everywhere
  else. See `Wardrik.Tool.Name`.
  """
  use WardrikCore.Private
  alias Wardrik.Context
  alias Wardrik.ToolCall

  @type answer ::
          {:ok, term()}
          | {:ok, term(), Context.t()}
          | {:error, term()}
          | {:error, term(), Context.t()}
          | {:park, term()}

  @type t :: %__MODULE__{
          name: String.t(),
          description: String.t(),
          schema: keyword() | map(),
          run: (map(), Context.t() -> answer()),
          annotations: %{optional(atom()) => term()},
          group: Wardrik.Tool.Group.t() | nil,
          private: map(),
          req_llm: ReqLLM.Tool.t()
        }

  @enforce_keys [:name, :description, :run, :req_llm]
  defstruct [
    :name,
    :description,
    :run,
    :req_llm,
    :group,
    schema: [],
    annotations: %{},
    private: %{}
  ]

  @doc """
  Builds a tool. Raises if a required option is missing.

  ## Options

    * `:name` - required.
    * `:description` - required. What the model reads to decide when to call it.
    * `:run` - required. A function of the arguments and the context.
    * `:schema` - a NimbleOptions keyword list or a JSON Schema map of the arguments. `[]` by
      default. The model is given a map without its `pattern`s, since providers read regular
      expressions differently or refuse them. Calls are still checked against all of it.
    * `:annotations` - see above.
    * `:group` - the `Wardrik.Tool.Group` the tool belongs to. A tool without a group is in every
      model call. See `Wardrik.ToolGroups`.
  """
  @spec new!(keyword()) :: t()
  def new!(opts) do
    {annotations, opts} = Keyword.pop(opts, :annotations, [])

    tool =
      __MODULE__
      |> struct!(Keyword.put(opts, :req_llm, nil))
      |> annotate(annotations)

    req_llm =
      ReqLLM.Tool.new!(
        name: Wardrik.Tool.Name.for_model(tool.name),
        description: tool.description,
        parameter_schema: offer(tool.schema),
        callback: fn _args -> {:error, :run_by_wardrik_core} end
      )

    %{tool | req_llm: req_llm}
  end

  defp offer(schema) when is_map(schema) do
    schema
    |> Map.delete("pattern")
    |> Map.new(fn
      {key, %{} = schemas} when key in ["properties", "$defs", "definitions"] ->
        {key, Map.new(schemas, fn {name, schema} -> {name, offer(schema)} end)}

      {key, schemas} when key in ["oneOf", "anyOf", "allOf"] and is_list(schemas) ->
        {key, Enum.map(schemas, &offer/1)}

      {key, %{} = schema} when key in ["items", "additionalProperties", "not"] ->
        {key, offer(schema)}

      other ->
        other
    end)
  end

  defp offer(schema), do: schema

  @doc "Adds `annotations`, such as `read_only: true`. Replaces any with the same key."
  @spec annotate(t(), keyword() | map()) :: t()
  def annotate(%__MODULE__{annotations: annotations} = tool, new),
    do: %{tool | annotations: Map.merge(annotations, Map.new(new))}

  @doc "Returns the annotation `key`, or `default` if the tool doesn't set it."
  @spec annotation(t(), atom(), term()) :: term()
  def annotation(%__MODULE__{annotations: annotations}, key, default \\ nil),
    do: Map.get(annotations, key, default)

  @doc "Returns whether a call to the tool is safe to repeat: it's `read_only` or `idempotent`."
  @spec repeatable?(t()) :: boolean()
  def repeatable?(%__MODULE__{} = tool),
    do: annotation(tool, :read_only) == true or annotation(tool, :idempotent) == true

  @doc """
  Runs the tool `call` names, after checking its arguments. Returns `{:error, reason}` if there's no
  such tool or the arguments don't match.
  """
  @spec call([t()], ToolCall.t(), Context.t()) :: answer()
  def call(tools, %ToolCall{} = call, %Context{} = context) do
    with %__MODULE__{} = tool <-
           Enum.find(tools, {:error, "Unknown tool: #{call.name}"}, &(&1.name == call.name)),
         {:ok, args} <- validate(tool, call.arguments) do
      tool.run.(args, context)
    end
  end

  defp validate(%__MODULE__{schema: schema}, args) when is_map(schema),
    do: ReqLLM.Schema.validate(args, schema)

  defp validate(%__MODULE__{req_llm: req_llm, schema: schema}, args) do
    with {:error, refused} <- ReqLLM.Tool.validate_input(req_llm, args) do
      json = ReqLLM.Schema.to_json(schema)

      case ReqLLM.Schema.validate(args, json) do
        {:ok, _args} -> {:error, refused}
        {:error, described} -> {:error, described}
      end
    end
  end
end

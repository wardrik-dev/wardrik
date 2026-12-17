defmodule Wardrik.MCP.Sources do
  @moduledoc false

  # The MCP servers saved with `knowledge: true` that an agent reaches and its tools don't list. The
  # model sees one tool that names them. Calling it with a source lists the source's read-only tools,
  # one line each. Calling it again with some of those opens them: `Wardrik.MCP.Sources.Loader` then
  # adds them to the conversation's next model calls.

  @behaviour Wardrik.Capability

  alias Wardrik.MCP.Capability
  alias Wardrik.MCP.Servers
  alias Wardrik.Reason
  alias Wardrik.Tool

  @open "knowledge_open"
  @longest_summary 200

  @impl Wardrik.Capability
  def tools(context, opts) do
    case list(context, opts) do
      sources when sources == %{} -> []
      sources -> [open(sources, opts)]
    end
  end

  @doc "Returns the sources' `Wardrik.MCP` names, by the names the agent knows them by."
  @spec list(Wardrik.Context.t(), keyword()) :: %{String.t() => String.t()}
  def list(context, opts) do
    mcp = Keyword.fetch!(opts, :mcp)
    keys = for {key, %{knowledge: true}} <- Servers.all(mcp), do: key
    if keys == [] or opts[:all], do: %{}, else: select(context, keys, opts)
  end

  defp select(context, keys, opts) do
    for {name, key} <- Capability.reach(context.agent_id, opts),
        key in keys,
        name not in Keyword.get(opts, :names, []),
        into: %{},
        do: {name, key}
  end

  @doc "Returns whether the model can open sources in this context."
  @spec offered?(Wardrik.Context.t()) :: boolean()
  def offered?(%{tools: tools}), do: Enum.any?(tools, &(&1.name == @open))

  @doc "Returns the tools that `messages` opened, as a source and the names of some of its tools."
  @spec list_opened([ReqLLM.Message.t()]) :: [{String.t(), [String.t()]}]
  def list_opened(messages) do
    for %{tool_calls: [_ | _] = calls} <- messages,
        call <- calls,
        ReqLLM.ToolCall.name(call) == @open,
        %{"source" => source, "tools" => [_ | _] = names} <- [ReqLLM.ToolCall.args_map(call)],
        uniq: true,
        do: {source, names}
  end

  @doc "Returns the read-only tools of the server `key` that `names` has."
  @spec pick_tools(String.t(), [String.t()], keyword()) :: [Tool.t()]
  def pick_tools(key, names, opts) do
    opts[:mcp]
    |> Servers.tools(key)
    |> select_read_only()
    |> Enum.filter(&(&1.name in names))
  end

  defp select_read_only(tools), do: Enum.filter(tools, &(Tool.annotation(&1, :read_only) == true))

  defp open(sources, opts) do
    names = Map.keys(sources)

    Tool.new!(
      name: @open,
      description:
        "Open tools of a connected knowledge source, when the answer may be there. First give only the source, to see what its tools do. Then give the source and the tools you need, and you can call them. The sources: #{Enum.join(names, ", ")}.",
      schema: [
        source: [type: {:in, names}, required: true, doc: "The source"],
        tools: [
          type: {:list, :string},
          doc: "The tools to open, by the names that the source's list gives"
        ]
      ],
      run: fn %{source: source} = args, context ->
        opts[:mcp]
        |> Servers.fetch_tools(sources[source], context)
        |> answer(source, Map.get(args, :tools, []))
      end,
      annotations: [read_only: true, idempotent: true]
    )
  end

  defp answer({:ok, tools}, source, names) do
    tools
    |> select_read_only()
    |> describe(source, names)
  end

  defp answer({:park, authorization}, _source, _names), do: {:park, authorization}

  defp answer({:error, reason}, source, _names),
    do: {:error, "#{source} didn't connect: #{Reason.message(reason)}"}

  defp describe([], source, _names),
    do: {:error, "#{source} has no tools that search or read now. Try again later."}

  defp describe(tools, source, []) do
    lines = Enum.map_join(tools, "\n", &"- #{&1.name}: #{summarize(&1.description)}")
    {:ok, "Call #{@open} again with the tools you need. The tools of #{source}:\n#{lines}"}
  end

  defp describe(tools, source, names) do
    case names -- Enum.map(tools, & &1.name) do
      [] ->
        {:ok, "You can now call #{Enum.join(names, ", ")}."}

      unknown ->
        {:error,
         "#{source} has no tool #{Enum.join(unknown, ", ")}. Call #{@open} with only the source to see its tools."}
    end
  end

  defp summarize(description) do
    description
    |> String.split(~r/(?<=[.!?])\s|\n/, parts: 2, trim: true)
    |> List.first("")
    |> String.slice(0, @longest_summary)
  end
end

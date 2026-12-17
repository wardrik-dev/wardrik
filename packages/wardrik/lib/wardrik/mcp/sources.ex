defmodule Wardrik.MCP.Sources do
  @moduledoc false

  # The MCP servers saved with `knowledge: true` that an agent reaches and its tools don't list. The
  # model sees one tool that names them. Calling it opens a source: `Wardrik.MCP.Sources.Loader`
  # then adds the source's read-only tools to the conversation's next model calls.

  @behaviour Wardrik.Capability

  alias Wardrik.MCP.Capability
  alias Wardrik.MCP.Servers
  alias Wardrik.Tool

  @open "knowledge_open"

  @impl Wardrik.Capability
  def tools(context, opts) do
    case list(context, opts) do
      sources when sources == %{} -> []
      sources -> [open(context, sources, opts)]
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

  @doc "Returns the names of the sources that `messages` opened."
  @spec list_opened([ReqLLM.Message.t()]) :: [String.t()]
  def list_opened(messages) do
    for %{tool_calls: [_ | _] = calls} <- messages,
        call <- calls,
        ReqLLM.ToolCall.name(call) == @open,
        %{"source" => source} <- [ReqLLM.ToolCall.args_map(call)],
        uniq: true,
        do: source
  end

  @doc "Returns the read-only tools of the server `key`."
  @spec read_tools(Wardrik.Context.t(), String.t(), keyword()) :: [Tool.t()]
  def read_tools(context, key, opts) do
    context
    |> Wardrik.MCP.tools(name: opts[:mcp], servers: key)
    |> Enum.filter(&(Tool.annotation(&1, :read_only) == true))
  end

  defp open(context, sources, opts) do
    names = Map.keys(sources)

    Tool.new!(
      name: @open,
      description:
        "Open a connected knowledge source, to get the tools that search and read it. Open one when the answer may be there. The sources: #{Enum.join(names, ", ")}.",
      schema: [source: [type: {:in, names}, required: true, doc: "The source to open"]],
      run: fn %{source: source}, _context ->
        context
        |> read_tools(sources[source], opts)
        |> answer(source)
      end,
      annotations: [read_only: true, idempotent: true]
    )
  end

  defp answer([], source),
    do: {:error, "#{source} has no tools that search or read now. Try again later."}

  defp answer(tools, source) do
    names = Enum.map_join(tools, ", ", & &1.name)
    {:ok, "Opened #{source}. You can now call #{names}."}
  end
end

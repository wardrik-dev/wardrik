defmodule Wardrik.ToolGroups do
  @moduledoc """
  Shows an agent a short list of its tools, and lets the agent open the ones that it needs.

  Every tool that you give an agent is described in every model call, which costs tokens and makes it
  harder for the model to choose. An agent with a large MCP server can have hundreds. With this
  capability, the agent first sees only the names of its large groups. Each group is a `Wardrik.Tool.Group`.
  [Tools](tools.md) introduces tools.

      WardrikCore.start_agent(
        agent_id: "support",
        model: "anthropic:claude-haiku-4-5",
        capabilities: [MyApp.CRM, Wardrik.ToolGroups]
      )

  A tool belongs to a group if it has a `Wardrik.Tool.Group`. The other tools are always sent.

    * A group's tools wait to be opened if their definitions are larger than 4 KB together. Smaller
      groups are always sent.
    * If any tools wait, the model also gets the tool `tools_open`. Its description lists each waiting
      group, with the names of its tools if it has 300 or fewer. A name costs about 5 tokens in every
      model call. Without the names, models often don't find a tool whose group has an unclear name.
    * The model opens tools by name. It can open a whole group that has 10 tools or fewer. For a
      larger group, `tools_open` answers with a list of what each tool does. It can also search the
      waiting tools.
    * An opened tool stays open for the rest of the conversation. If the messages that opened it are
      summarized or cleared, it waits again.
    * A model call gets at most 128 tools. If more are open, the ones opened last are sent.

  This changes only what the model is sent. The agent still has all its tools, so middleware,
  policies and approvals work the same. If the model calls a waiting tool without opening it, the call
  runs, and the tool is open from then on.
  """

  @behaviour Wardrik.Capability

  alias Wardrik.Context
  alias Wardrik.Tool

  @open "tools_open"
  @always_sent_bytes 4_096
  @most_named 300
  @most_opened_together 10
  @most_listed 50
  @most_sent 128
  @longest_summary 200

  @impl Wardrik.Capability
  def tools(_context, _opts), do: [build_open([])]

  @doc """
  Returns the tools a model call with `context` is sent.

  They are all its tools unless one of them is `tools_open`. The opened tools come last, in the order
  they were opened, so a provider's cache of the tools before them stays valid.
  """
  @spec list_sent(Context.t()) :: [Tool.t()]
  def list_sent(%Context{tools: tools, messages: messages}) do
    {open, held} = Enum.split_with(tools, &(&1.name == @open))
    waiting = if open == [], do: [], else: list_waiting(held)
    select(held, waiting, messages)
  end

  defp select(held, [], _messages), do: held

  defp select(held, waiting, messages) do
    always = held -- waiting
    room = max(@most_sent - length(always) - 1, 0)

    opened =
      messages
      |> list_opened(waiting)
      |> Enum.take(-room)

    always ++ [build_open(waiting)] ++ opened
  end

  defp list_waiting(tools) do
    tools
    |> group()
    |> Enum.filter(fn {_group, tools} -> count_bytes(tools) > @always_sent_bytes end)
    |> Enum.flat_map(fn {_group, tools} -> tools end)
  end

  defp group(tools) do
    tools
    |> Enum.reject(&is_nil(&1.group))
    |> Enum.group_by(& &1.group.name)
    |> Enum.sort()
  end

  defp count_bytes(tools), do: Enum.sum_by(tools, &count_tool_bytes/1)

  defp count_tool_bytes(tool) do
    tool.req_llm
    |> ReqLLM.Tool.to_schema()
    |> JSON.encode!()
    |> byte_size()
  end

  defp list_opened(messages, waiting) do
    for %{role: :assistant, tool_calls: [_ | _] = calls} <- messages,
        call <- calls,
        name <- list_names(call),
        tool <- find(waiting, name),
        uniq: true,
        do: tool
  end

  defp list_names(call) do
    case {ReqLLM.ToolCall.name(call), ReqLLM.ToolCall.args_map(call)} do
      {@open, %{"names" => names}} when is_list(names) -> names
      {@open, _args} -> []
      {name, _args} -> [name]
    end
  end

  defp find(waiting, name) do
    case list_group(waiting, name) do
      [] -> Enum.filter(waiting, &(name in [&1.name, &1.req_llm.name]))
      tools when length(tools) <= @most_opened_together -> tools
      _large -> []
    end
  end

  defp list_group(waiting, name), do: Enum.filter(waiting, &(&1.group.name == name))

  defp build_open(waiting) do
    Tool.new!(
      name: @open,
      description: """
      Open more of your tools. You can't see a tool's arguments until you open it. Open all the tools \
      that the work needs in one call, then call them. They stay open for the rest of the \
      conversation. Your tools that aren't open yet, by group:
      #{describe_groups(waiting)}\
      """,
      schema: [
        names: [
          type: {:list, :string},
          default: [],
          doc:
            "The tools to open, by name. The name of a group with #{@most_opened_together} tools or fewer opens all of them. The name of a larger group lists its tools."
        ],
        query: [
          type: :string,
          doc: "Words to find tools by what they do, such as `create issue`. This opens nothing."
        ]
      ],
      run: &answer/2,
      annotations: [read_only: true, idempotent: true]
    )
  end

  defp describe_groups(waiting) do
    waiting
    |> group()
    |> Enum.map_join("\n", &describe_group/1)
  end

  defp describe_group({name, [%{group: group} | _rest] = tools}) do
    ["- #{name} (#{length(tools)} tools).", group.summary, name_tools(tools)]
    |> Enum.reject(&(&1 == ""))
    |> Enum.join(" ")
  end

  defp name_tools(tools) when length(tools) > @most_named, do: ""
  defp name_tools(tools), do: "Tools: #{join_names(tools)}"

  defp join_names(tools), do: Enum.map_join(tools, ", ", & &1.req_llm.name)

  defp answer(args, %Context{tools: tools}) do
    waiting = list_waiting(tools)
    names = Map.get(args, :names, [])
    opened = for name <- names, tool <- find(waiting, name), uniq: true, do: tool
    large = Enum.filter(names, &large?(waiting, &1))
    unknown = Enum.reject(names, &(large?(waiting, &1) or find(waiting, &1) != []))

    answers =
      describe_opened(opened) ++
        Enum.map(large, &describe_large(waiting, &1)) ++
        describe_found(waiting, args[:query]) ++
        describe_unknown(unknown)

    reply(answers, names -- unknown, args[:query])
  end

  defp reply([], _known, _query),
    do: {:error, "Give the names of the tools to open, or a query to find them."}

  defp reply(answers, [], nil), do: {:error, Enum.join(answers, "\n\n")}
  defp reply(answers, _known, _query), do: {:ok, Enum.join(answers, "\n\n")}

  defp large?(waiting, name),
    do: length(list_group(waiting, name)) > @most_opened_together

  defp describe_opened([]), do: []
  defp describe_opened(tools), do: ["You can now call #{join_names(tools)}."]

  defp describe_large(waiting, name) do
    tools = list_group(waiting, name)
    "#{name} has #{length(tools)} tools. Open the ones you need by name.\n#{list_lines(tools)}"
  end

  defp describe_found(_waiting, nil), do: []

  defp describe_found(waiting, query) do
    case search(waiting, query) do
      [] ->
        ["No tool matches #{query}. Try other words."]

      tools ->
        ["Tools that match #{query}. Open the ones you need by name.\n#{list_lines(tools)}"]
    end
  end

  defp describe_unknown([]), do: []

  defp describe_unknown(names),
    do: ["No tool or group that waits to be opened is named #{Enum.join(names, ", ")}."]

  defp list_lines(tools) do
    {shown, more} = Enum.split(tools, @most_listed)
    lines = Enum.map(shown, &"- #{&1.req_llm.name}: #{summarize(&1.description)}")
    Enum.join(lines ++ describe_more(more), "\n")
  end

  defp describe_more([]), do: []

  defp describe_more(more),
    do: ["#{length(more)} more tools aren't listed. Find them with a query."]

  defp summarize(description) do
    description
    |> String.split(~r/(?<=[.!?])\s|\n/, parts: 2, trim: true)
    |> List.first("")
    |> String.slice(0, @longest_summary)
  end

  defp search(waiting, query) do
    words =
      query
      |> String.downcase()
      |> String.split(~r/[^\p{L}\p{N}]+/u, trim: true)

    waiting
    |> Enum.map(&{score(&1, words), &1})
    |> Enum.reject(fn {score, _tool} -> score == 0 end)
    |> Enum.sort_by(fn {score, _tool} -> -score end)
    |> Enum.map(fn {_score, tool} -> tool end)
  end

  defp score(tool, words) do
    name = String.downcase(tool.name)
    description = String.downcase(tool.description)
    Enum.sum_by(words, &score_word(&1, name, description))
  end

  defp score_word(word, name, description) do
    cond do
      String.contains?(name, word) -> 3
      String.contains?(description, word) -> 1
      true -> 0
    end
  end
end

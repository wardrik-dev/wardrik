defmodule Wardrik.ToolGroupsTest do
  use ExUnit.Case, async: true

  alias Wardrik.Context
  alias Wardrik.Tool
  alias Wardrik.ToolCall
  alias Wardrik.ToolGroups

  @long String.duplicate("Read this before you call it. ", 40)

  defp build_tool(name, opts \\ []) do
    defaults = [
      name: name,
      description: "Runs #{name}. #{@long}",
      run: fn _, _ -> {:ok, name} end
    ]

    defaults
    |> Keyword.merge(opts)
    |> Tool.new!()
  end

  defp build_group(name, count, opts \\ []) do
    group = Tool.Group.new(name, opts)
    for index <- 1..count, do: build_tool("#{name}__t#{index}", group: group)
  end

  defp build_context(tools, calls \\ []) do
    context = Context.new(tools: [])
    messages = for {name, args} <- calls, do: build_message(name, args)
    %{context | tools: tools ++ ToolGroups.tools(context, []), messages: messages}
  end

  defp build_message(name, args) do
    call = ReqLLM.ToolCall.new("c1", name, JSON.encode!(args))
    ReqLLM.Context.assistant("", tool_calls: [call])
  end

  defp list_sent(context) do
    context
    |> ToolGroups.list_sent()
    |> Enum.map(& &1.name)
  end

  defp open(context, args) do
    call = %ToolCall{id: "c1", name: "tools_open", arguments: args}
    Tool.call(context.tools, call, context)
  end

  defp describe_open(context) do
    context
    |> ToolGroups.list_sent()
    |> Enum.find(&(&1.name == "tools_open"))
    |> Map.fetch!(:description)
  end

  test "sends every tool of an agent without the capability" do
    context = Context.new(tools: build_group("crm", 5))
    assert ToolGroups.list_sent(context) == context.tools
  end

  test "sends tools without a group, and small groups, without tools_open" do
    small = build_tool("wiki__search", description: "Searches.", group: Tool.Group.new("wiki"))
    context = build_context([build_tool("read_file"), small])
    assert list_sent(context) == ["read_file", "wiki__search"]
  end

  test "a large group waits, and tools_open describes it" do
    tools =
      build_group("crm", 5, summary: "Look up customers.") ++
        build_group("erp", 300) ++ build_group("hr", 301)

    context = build_context([build_tool("read_file") | tools])

    assert list_sent(context) == ["read_file", "tools_open"]
    description = describe_open(context)
    assert description =~ "- crm (5 tools). Look up customers. Tools: crm__t1, crm__t2"
    assert description =~ ~r/- erp \(300 tools\)\. Tools: erp__t1, .+, erp__t300$/m
    assert description =~ ~r/- hr \(301 tools\)\.$/
  end

  test "opened tools come last, in the order they were opened" do
    tools = build_group("crm", 5) ++ [build_tool("read_file")]

    calls = [
      {"tools_open", %{"names" => ["crm__t4"]}},
      {"crm__t2", %{}},
      {"tools_open", %{"names" => ["crm__t4", "gone"]}}
    ]

    context = build_context(tools, calls)
    assert list_sent(context) == ["read_file", "tools_open", "crm__t4", "crm__t2"]
  end

  test "the name of a small group opens all of it, and of a large one lists it" do
    context = build_context(build_group("crm", 5) ++ build_group("erp", 11))

    assert {:ok, opened} = open(context, %{"names" => ["crm"]})
    assert opened == "You can now call crm__t1, crm__t2, crm__t3, crm__t4, crm__t5."

    assert {:ok, listed} = open(context, %{"names" => ["erp"]})
    assert listed =~ "erp has 11 tools. Open the ones you need by name.\n- erp__t1: Runs erp__t1."

    message = build_message("tools_open", %{"names" => ["crm", "erp"]})

    sent = list_sent(%{context | messages: [message]})
    assert "crm__t5" in sent
    refute "erp__t1" in sent
  end

  test "a query finds tools by what they do and opens none" do
    group = Tool.Group.new("crm")
    refund = build_tool("crm__refund", description: "Pays money back. #{@long}", group: group)
    context = build_context([refund | build_group("crm", 5)])

    assert {:ok, found} = open(context, %{"query" => "money"})
    assert found =~ "- crm__refund: Pays money back."
    refute found =~ "crm__t1"

    calls = build_message("tools_open", %{"query" => "money"})
    assert list_sent(%{context | messages: [calls]}) == ["tools_open"]
  end

  test "says what it couldn't open" do
    context = build_context(build_group("crm", 5))
    assert {:error, unknown} = open(context, %{"names" => ["nope"]})
    assert unknown == "No tool or group that waits to be opened is named nope."
    assert {:error, "Give the names of the tools" <> _rest} = open(context, %{})
  end

  test "a model sees and opens a long tool name in its shortened form" do
    name = "crm__" <> String.duplicate("a", 80)
    long = build_tool(name, group: Tool.Group.new("crm"))
    short = Tool.Name.for_model(name)
    context = build_context([long | build_group("crm", 5)])

    assert describe_open(context) =~ short
    calls = build_message("tools_open", %{"names" => [short]})
    assert list_sent(%{context | messages: [calls]}) == ["tools_open", name]
  end

  test "sends at most 128 tools, keeping the ones opened last" do
    tools = build_group("crm", 200)
    names = Enum.map(tools, & &1.name)
    context = build_context(tools, [{"tools_open", %{"names" => names}}])
    sent = list_sent(context)
    assert Enum.count(sent) == 128
    assert List.last(sent) == "crm__t200"
    refute "crm__t1" in sent
  end

  test "a call without tools, such as one that summarizes, stays without them" do
    assert list_sent(%{build_context(build_group("crm", 5)) | tools: []}) == []
  end
end

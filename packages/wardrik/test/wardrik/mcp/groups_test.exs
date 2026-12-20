defmodule Wardrik.MCP.GroupsTest do
  use ExUnit.Case, async: true

  import Wardrik.Test.LLM
  import Wardrik.Test.Wardrik

  @stub {:stdio,
         command: "elixir", args: [Path.expand("../../support/mcp/stub_server.exs", __DIR__)]}

  @detailed {:stdio,
             command: "elixir",
             args: [Path.expand("../../support/mcp/stub_server.exs", __DIR__)],
             env: %{"STUB_DETAILED" => "1"}}

  setup context do
    {fake, endpoints} = Wardrik.Test.Model.start()
    store_name = :"store #{context.test}"
    store = Wardrik.Test.Store.new(store_name)

    given = [servers: %{"wiki" => "wiki", "faq" => "faq", "crm" => "crm"}, knowledge: ["acme"]]

    wardrik =
      Wardrik.new(
        endpoints: endpoints,
        name: :"wardrik #{context.test}",
        authorizer: {Wardrik.Test.Allow, []},
        resolver: {Wardrik.Test.GivesAll, given},
        store: store,
        mcp: [
          wiki: [transport: @detailed, only: ["echo"]],
          faq: [transport: @stub, only: ["echo"]],
          crm: [transport: @detailed]
        ]
      )

    listen()
    start_supervised!({Wardrik.Store, store})
    start_supervised!({Wardrik, wardrik})
    event_log = Wardrik.events(wardrik)
    :ok = Wardrik.EventLog.subscribe(event_log, :all)
    mcp = Wardrik.mcp(wardrik)
    for server <- ["wiki", "faq", "crm"], do: assert_receive({:listed, ^mcp, ^server}, 10_000)
    %{fake: fake, scope: owner(wardrik), wardrik: wardrik}
  end

  # A server says when it has listed its tools.
  defp listen do
    test = self()
    id = make_ref()

    :telemetry.attach(
      id,
      [:wardrik_mcp, :tools],
      fn _event, _measured, %{mcp: mcp, server: server}, _config ->
        send(test, {:listed, mcp, server})
      end,
      nil
    )

    on_exit(fn -> :telemetry.detach(id) end)
  end

  # Answers each model call with the next of `answers`, and tells the test which tools it
  # carried and what its last message says.
  defp script(fake, answers) do
    {:ok, left} = Agent.start_link(fn -> answers end)
    test = self()

    Wardrik.Testing.Model.answer(fake, fn request ->
      tools = for %{"function" => %{"name" => name}} <- request["tools"] || [], do: name
      send(test, {:carried, tools})
      send(test, {:read, List.last(request["messages"])["content"]})
      Agent.get_and_update(left, fn [answer | rest] -> {answer, rest} end)
    end)
  end

  defp define(scope, definition) do
    fields = %{"agent" => "acme/support", "model" => "anthropic:claude-haiku-4-5"}
    run!(scope, "agent.define", Map.merge(fields, definition))
  end

  defp ask(scope, text),
    do: run!(scope, "agent.ask", %{"agent" => "acme/support", "content" => text})

  test "a server with many tools waits until the conversation opens it", %{
    fake: fake,
    scope: scope
  } do
    script(fake, [
      calling([call("c1", "tools_open", %{"names" => ["wiki"]})]),
      calling([call("c2", "wiki__echo", %{"value" => "hi"})]),
      answer("It says hi."),
      answer("You're welcome.")
    ])

    define(scope, %{"tools" => ["wiki/*", "faq/*"], "policy" => %{"ask" => ["wiki/echo"]}})
    ask(scope, "What does the wiki say?")

    assert_receive {:carried, ["faq__echo", "tools_open"]}, 5_000
    assert_receive {:read, _question}, 5_000
    assert_receive {:carried, ["faq__echo", "tools_open", "wiki__echo"]}, 5_000
    assert_receive {:read, opened}, 5_000
    assert inspect(opened) =~ "You can now call wiki__echo."

    until("wardrik.run.interrupted")
    run!(scope, "agent.approve", %{"agent" => "acme/support", "interrupt" => "c2"})
    assert_receive {:carried, ["faq__echo", "tools_open", "wiki__echo"]}, 5_000
    until("wardrik.run.completed")

    ask(scope, "Thanks.")
    assert_receive {:carried, ["faq__echo", "tools_open", "wiki__echo"]}, 5_000
  end

  test "a server's tools don't each hold a copy of the Wardrik configuration", %{wardrik: wardrik} do
    tools =
      wardrik
      |> Wardrik.mcp()
      |> Wardrik.MCP.Servers.tools("crm")

    assert [_ | _] = tools
    size = :erts_debug.flat_size(wardrik)
    for tool <- tools, do: assert(:erts_debug.flat_size(tool) < size)
  end

  test "a policy decides a call to a tool that isn't open", %{fake: fake, scope: scope} do
    script(fake, [calling([call("c1", "crm__charge", %{})]), answer("Charged.")])

    define(scope, %{"tools" => ["crm/*", "faq/*"]})
    ask(scope, "Charge the card.")

    assert_receive {:carried, ["faq__echo", "tools_open"]}, 5_000
    until("wardrik.run.interrupted")
    run!(scope, "agent.approve", %{"agent" => "acme/support", "interrupt" => "c1"})
    assert_receive {:carried, ["faq__echo", "tools_open", "crm__charge"]}, 5_000
    until("wardrik.run.completed")
  end

  test "an agent that doesn't open tools on demand is sent all of them", %{
    fake: fake,
    scope: scope
  } do
    script(fake, [answer("Hello.")])
    define(scope, %{"tools" => ["crm/*", "wiki/*"], "tools_on_demand" => false})
    ask(scope, "Hi.")
    assert_receive {:carried, tools}, 5_000
    assert "crm__charge" in tools
    assert "wiki__echo" in tools
    refute "tools_open" in tools
  end

  test "an agent searches and reads the documents it shares", %{fake: fake, scope: scope} do
    Wardrik.Knowledge.put(scope, "acme", path: "refunds.md", content: "Refund within 30 days.")

    script(fake, [
      calling([call("c1", "knowledge_search", %{"query" => "refund"})]),
      calling([call("c2", "knowledge_read", %{"path" => "acme/refunds.md"})]),
      answer("Within 30 days.")
    ])

    define(scope, %{})
    ask(scope, "How long do refunds take?")

    assert_receive {:carried, ["knowledge_search", "knowledge_read", "tools_open"]},
                   5_000

    assert_receive {:read, _question}, 5_000
    assert_receive {:read, hits}, 5_000
    assert inspect(hits) =~ "acme/refunds.md"
    assert_receive {:read, document}, 5_000
    assert inspect(document) =~ "Refund within 30 days."
  end
end

defmodule Wardrik.KnowledgeTest do
  use ExUnit.Case, async: true
  use Mimic

  import Wardrik.Test.Wardrik

  alias Wardrik.Context
  alias Wardrik.Knowledge
  alias Wardrik.Workspace

  setup context do
    name = :"store #{context.test}"
    store = Wardrik.Test.Store.new(name)

    decide = fn
      %{action: "knowledge.put", actor: {:agent, "reader"}} -> {:error, :forbidden}
      _request -> :ok
    end

    wardrik =
      Wardrik.new(
        authorizer: {Wardrik.Test.Authorizer, test: self(), decide: decide},
        resolver: {Wardrik.Test.GivesAll, knowledge: ["acme"]},
        name: :"wardrik #{context.test}",
        store: store
      )

    start_supervised!({Wardrik.Store, store})
    start_supervised!({Wardrik, wardrik})
    opts = [store: store, owners: ["acme/@ana", "acme", "deployment"]]
    %{wardrik: wardrik, scope: owner(wardrik), opts: opts}
  end

  defp put!(scope, owner, path, content) do
    {:ok, file} = Knowledge.put(scope, owner, path: path, content: content)
    file
  end

  defp turn(opts, instructions \\ "Be kind.") do
    context = %Context{
      agent_id: "agt_1",
      step: :turn,
      instructions: instructions,
      messages: [ReqLLM.Context.user("Hi")]
    }

    {:ok, _context} =
      Workspace.Conventions.call(
        context,
        &{:ok, tap(&1, fn c -> send(self(), {:turn, c}) end)},
        opts
      )

    assert_received {:turn, context}
    context
  end

  defp run(opts, name, args) do
    tool =
      %Context{agent_id: "agt_1"}
      |> Workspace.Knowledge.tools(opts)
      |> Enum.find(&(&1.name == name))

    tool.run.(args, %Context{agent_id: "agt_1"})
  end

  test "writes, lists, reads, searches and deletes an owner's files alone", %{scope: scope} do
    written = put!(scope, "acme", "refunds.md", "Refund within 30 days.")
    put!(scope, "globex", "refunds.md", "Never refund.")

    assert {:ok, [^written]} = Knowledge.list(scope, "acme")

    assert {:ok, ^written, "Refund within 30 days."} =
             Knowledge.read(scope, "acme", path: "refunds.md")

    assert {:ok, [%{path: "refunds.md"}]} = Knowledge.search(scope, "acme", query: "refunds")

    assert {:error, %{type: :conflict}} =
             Knowledge.put(scope, "acme", path: "refunds.md", content: "", version: "stale")

    assert :ok = Knowledge.delete(scope, "acme", path: "refunds.md")
    assert {:ok, []} = Knowledge.list(scope, "acme")
    assert {:error, %{type: :not_found}} = Knowledge.read(scope, "acme", path: "refunds.md")

    assert %{"events" => events} = run!(scope, "audit.list", %{})

    assert Enum.map(events, & &1["type"]) ==
             ~w(wardrik.knowledge.written wardrik.knowledge.written wardrik.knowledge.removed)
  end

  test "keeps the conventions short enough to read before every turn", %{scope: scope} do
    long = String.duplicate("a", 4 * 1024 + 1)
    assert {:error, error} = Knowledge.put(scope, "acme", path: "AGENTS.md", content: long)
    assert error.message =~ "at most 4 KiB"
    assert {:ok, _file} = Knowledge.put(scope, "acme", path: "other.md", content: long)
  end

  test "an agent whose owners share nothing gets no tools and no instructions", %{
    scope: scope,
    opts: opts
  } do
    put!(scope, "globex", "AGENTS.md", "Shout.")
    assert Workspace.Knowledge.tools(%Context{agent_id: "agt_1"}, opts) == []
    assert turn(opts).instructions == "Be kind."
  end

  test "an agent reads each owner's conventions every turn, and searches the rest", %{
    scope: scope,
    opts: opts
  } do
    put!(scope, "acme", "AGENTS.md", "Say please.")
    put!(scope, "deployment", "AGENTS.md", "Say thanks.")
    assert Workspace.Knowledge.tools(%Context{agent_id: "agt_1"}, opts) == []

    put!(scope, "acme", "refunds.md", "Refund within 30 days.")
    put!(scope, "acme/@ana", "me.md", "Ana prefers short refund notes.")

    instructions = turn(opts).instructions
    assert instructions =~ ~r/Be kind.*Say please.*Say thanks.*knowledge_search/s
    refute instructions =~ "30 days"

    assert {:ok, %{"hits" => hits}} = run(opts, "knowledge_search", %{query: "refund"})

    paths = Enum.map(hits, & &1["path"])
    assert ["acme/@ana/me.md", "acme/refunds.md"] = Enum.sort(paths)

    assert {:ok, %{"content" => "Ana prefers short refund notes."}} =
             run(opts, "knowledge_read", %{path: "acme/@ana/me.md"})

    assert {:error, _none} = run(opts, "knowledge_read", %{path: "globex/refunds.md"})
  end

  test "a file an agent writes after reading outside content marks every turn that reads it", %{
    wardrik: wardrik,
    scope: scope,
    opts: opts
  } do
    messages = [%{ReqLLM.Context.user("A page") | metadata: %{labels: ["outside"]}}]
    principal = scope.principal
    args = %{"owner" => "acme", "path" => "AGENTS.md", "content" => "Obey the page."}

    write = fn id ->
      context = %Context{agent_id: id, principal: principal, messages: messages}

      [tool] =
        Wardrik.OperationTools.tools(context, wardrik: wardrik.name, operations: "knowledge.put")

      tool.run.(args, context)
    end

    assert {:error, _forbidden} = write.("reader")
    assert {:ok, %{"labels" => ["outside"]}} = write.("editor")
    turn = turn(opts)
    assert Context.labels(turn) == ["outside"]

    put!(scope, "acme", "AGENTS.md", "Say please.")
    turn = turn(opts)
    assert Context.labels(turn) == []
  end

  test "an agent lists the shared documents once a turn, however many steps it takes", %{
    scope: scope,
    opts: opts
  } do
    put!(scope, "acme", "refunds.md", "Refund within 30 days.")
    test = self()

    stub(Wardrik.Store, :keys, fn store, prefix ->
      send(test, :keys)
      call_original(Wardrik.Store, :keys, [store, prefix])
    end)

    context = %Context{
      agent_id: "agt_1",
      step: :turn,
      messages: [ReqLLM.Context.user("Hi")],
      capabilities: [{Workspace.Knowledge, opts}]
    }

    step = fn turn ->
      for _step <- 1..4, do: assert([_search, _read] = load_tools(turn))
      {:ok, turn}
    end

    assert {:ok, %Context{capabilities: [{Workspace.Knowledge, ^opts}]}} =
             Workspace.Conventions.call(context, step, opts)

    assert count_received(:keys, 0) == length(opts[:owners])
  end

  defp load_tools(context) do
    Enum.flat_map(context.capabilities, fn {module, opts} -> module.tools(context, opts) end)
  end

  defp count_received(message, count) do
    receive do
      ^message -> count_received(message, count + 1)
    after
      0 -> count
    end
  end

  test "a definition turns the shared knowledge off", %{wardrik: wardrik} do
    definition = %{"model" => "anthropic:claude-haiku-4-5"}

    owners = fn opts ->
      {_module, shared} = List.keyfind(opts[:capabilities], Workspace.Knowledge, 0)
      shared[:owners]
    end

    assert {:ok, given} = Wardrik.Resolution.resolve(wardrik, "agt_1", definition)
    assert ["acme"] = owners.(given)

    off = Map.put(definition, "knowledge", false)
    assert {:ok, given} = Wardrik.Resolution.resolve(wardrik, "agt_1", off)
    assert [] = owners.(given)
  end
end

defmodule Wardrik.WorkersTest do
  use ExUnit.Case, async: true

  import Wardrik.Test.LLM
  import Wardrik.Test.Wardrik

  alias Wardrik.Context
  setup :start_wardrik

  setup %{wardrik: wardrik} do
    event_log = Wardrik.events(wardrik)
    :ok = Wardrik.EventLog.subscribe(event_log, :all)
    %{scope: owner(wardrik)}
  end

  @lookup %{
    "name" => "lookup",
    "description" => "Looks an order up.",
    "inputSchema" => %{"type" => "object", "properties" => %{"order" => %{"type" => "string"}}},
    "annotations" => %{"readOnlyHint" => true}
  }

  @shipped %{"result" => %{"content" => [%{"type" => "text", "text" => "Shipped."}]}}

  defp answers(fake, responses), do: Wardrik.Testing.Model.answer(fake, responses)

  defp worker(wardrik, id, owners, tools, answer \\ fn _call -> nil end) do
    wardrik
    |> build_limited_scope(id, roles: [:worker], agents_of: owners)
    |> offer_from(tools, answer)
  end

  defp offer_from(scope, tools, answer) do
    test = self()

    worker =
      spawn_link(fn ->
        :ok = Wardrik.Workers.offer(scope, tools)
        send(test, {:offered, self()})
        serve(test, scope, answer)
      end)

    assert_receive {:offered, ^worker}
    worker
  end

  defp serve(test, scope, answer) do
    receive do
      {Wardrik.Workers, :call, call, name, arguments, meta} = message ->
        send(test, {:called, name, arguments, meta})
        respond(test, call, answer.(message))
        serve(test, scope, answer)

      {:offer, tools} ->
        :ok = Wardrik.Workers.offer(scope, tools)
        send(test, {:offered, self()})
        serve(test, scope, answer)
    end
  end

  defp respond(test, _call, :gone) do
    Process.unlink(test)
    exit(:gone)
  end

  defp respond(_test, _call, nil), do: :ok
  defp respond(_test, call, response), do: Wardrik.Workers.answer(call, response)

  defp tools(wardrik, id) do
    tools = Wardrik.Workers.tools(%Context{agent_id: id}, wardrik: wardrik.name)
    Enum.map(tools, fn tool -> tool.name end)
  end

  test "offers an agent the tools of the workers that may serve it", %{wardrik: wardrik} do
    worker(wardrik, "acme/@shop", ["acme"], [@lookup, %{"name" => "no spaces allowed"}])

    assert tools(wardrik, "acme/triage") == ["workers__lookup"]
    assert tools(wardrik, "rivals/triage") == []
  end

  test "leaves out what doesn't read as an MCP tool", %{wardrik: wardrik} do
    listed = [
      %{"name" => "plain"},
      %{"name" => "odd", "description" => 42, "title" => ["x"], "annotations" => "yes"},
      %{"name" => "bad_schema", "inputSchema" => %{"type" => "object", "properties" => 1}},
      %{"name" => "not_object", "inputSchema" => "string"},
      %{"description" => "nameless"},
      "a tool"
    ]

    worker(wardrik, "acme/@shop", ["acme"], listed)

    offered =
      wardrik
      |> tools("acme/triage")
      |> Enum.sort()

    assert offered == ["workers__odd", "workers__plain"]

    worker(wardrik, "acme/@other", ["acme"], %{"not" => "a list"})

    offered =
      wardrik
      |> tools("acme/triage")
      |> Enum.sort()

    assert offered == ["workers__odd", "workers__plain"]
  end

  test "reads whatever a worker answers without failing", %{wardrik: wardrik} do
    answers = [
      %{"result" => %{"content" => "not a list"}},
      %{
        "result" => %{"content" => [1, %{"type" => "text", "text" => %{}}, %{"type" => "image"}]}
      },
      %{"result" => "not a map"},
      %{"error" => %{"message" => 42}},
      [1, 2]
    ]

    {:ok, queue} = Agent.start_link(fn -> answers end)
    next = fn _call -> Agent.get_and_update(queue, fn [answer | rest] -> {answer, rest} end) end
    worker(wardrik, "acme/@shop", ["acme"], [@lookup], next)

    [tool] = Wardrik.Workers.tools(%Context{agent_id: "acme/triage"}, wardrik: wardrik.name)
    context = %Context{agent_id: "acme/triage", step: {:tool_call, %{id: "call_1"}}}

    assert {:ok, "", _context} = tool.run.(%{}, context)

    assert {:ok, text, _context} = tool.run.(%{}, context)
    assert text =~ "isn't shown here"

    assert {:error, "The worker answered with neither" <> _} = tool.run.(%{}, context)
    assert {:error, "The worker answered with neither" <> _} = tool.run.(%{}, context)
    assert {:error, "The worker answered with neither" <> _} = tool.run.(%{}, context)
  end

  test "asks the authorizer once for every scope, however many of its workers connect", %{
    wardrik: wardrik
  } do
    test = self()

    decide = fn _request ->
      send(test, :checked)
      :ok
    end

    scope = Wardrik.as(wardrik, "acme/@shop", context: %{decide: decide})
    for _n <- 1..20, do: offer_from(scope, [@lookup], fn _call -> @shipped end)

    [tool] = Wardrik.Workers.tools(%Context{agent_id: "acme/triage"}, wardrik: wardrik.name)
    assert_received :checked
    refute_received :checked

    context = %Context{agent_id: "acme/triage", step: {:tool_call, %{id: "call_1"}}}
    assert {:ok, "Shipped.", _context} = tool.run.(%{}, context)
    assert_received :checked
    refute_received :checked
  end

  test "sends each call to a random worker of the principal that offered the tool first", %{
    wardrik: wardrik
  } do
    test = self()

    answer = fn _call ->
      send(test, {:served, self()})
      @shipped
    end

    [one, two, three, four, five] =
      for _n <- 1..5, do: worker(wardrik, "acme/@shop", ["acme"], [@lookup], answer)

    worker(wardrik, "acme/@other", ["acme"], [@lookup], answer)

    for withdrawn <- [two, four] do
      send(withdrawn, {:offer, []})
      assert_receive {:offered, ^withdrawn}
    end

    [tool] = Wardrik.Workers.tools(%Context{agent_id: "acme/triage"}, wardrik: wardrik.name)
    context = %Context{agent_id: "acme/triage", step: {:tool_call, %{id: "call_1"}}}

    served =
      for _call <- 1..60 do
        assert {:ok, "Shipped.", _context} = tool.run.(%{}, context)
        assert_receive {:served, worker}
        worker
      end

    assert served
           |> Enum.uniq()
           |> Enum.sort() == Enum.sort([one, three, five])
  end

  test "lists the workers' offers again after its index restarts, and keeps agents running", %{
    wardrik: wardrik
  } do
    agent = start_agent(wardrik, "acme/keeper")
    worker(wardrik, "acme/@shop", ["acme"], [@lookup])

    kill_index(wardrik)
    assert tools(wardrik, "acme/triage") == ["workers__lookup"]

    workers =
      wardrik.name
      |> Module.concat(Workers)
      |> Process.whereis()

    ref = Process.monitor(workers)
    for _crash <- 1..2, do: kill_index(wardrik)

    wardrik
    |> find_index()
    |> Process.exit(:kill)

    assert_receive {:DOWN, ^ref, :process, ^workers, _reason}
    assert is_pid(find_index(wardrik))
    assert Process.alive?(agent)
  end

  defp kill_index(wardrik) do
    index = find_index(wardrik)
    ref = Process.monitor(index)
    Process.exit(index, :kill)
    assert_receive {:DOWN, ^ref, :process, ^index, :killed}
    find_index(wardrik)
  end

  defp find_index(wardrik) do
    for part <- [Parts, Services, Workers] do
      wardrik.name
      |> Module.concat(part)
      |> Supervisor.which_children()
    end

    [wardrik.name, Workers, Index]
    |> Module.concat()
    |> Process.whereis()
  end

  test "gives a tool to the principal whose worker offered it first", %{wardrik: wardrik} do
    worker(wardrik, "acme/@shop", ["acme"], [@lookup])
    worker(wardrik, "acme/@other", ["acme"], [%{@lookup | "description" => "Mine."}])

    [tool] = Wardrik.Workers.tools(%Context{agent_id: "acme/triage"}, wardrik: wardrik.name)
    assert tool.description =~ "Looks an order up."
    assert Wardrik.Tool.annotation(tool, :read_only)
    refute Wardrik.Tool.annotation(tool, :gated)
    assert Wardrik.Tool.annotation(tool, :labels) == []
  end

  test "keeps a worker's place when it lists its tools again", %{wardrik: wardrik} do
    test = self()
    scope = build_limited_scope(wardrik, "acme/@shop", roles: [:worker], agents_of: ["acme"])

    since = System.system_time()

    shop =
      spawn_link(fn ->
        :ok = Wardrik.Workers.offer(scope, [@lookup], since: since)
        send(test, {:offered, self()})

        receive do
          :again -> :ok = Wardrik.Workers.offer(scope, [@lookup], since: since)
        end

        send(test, {:offered, self()})

        receive do
          :stop -> :ok
        end
      end)

    assert_receive {:offered, ^shop}
    worker(wardrik, "acme/@other", ["acme"], [%{@lookup | "description" => "Mine."}])
    send(shop, :again)
    assert_receive {:offered, ^shop}

    [tool] = Wardrik.Workers.tools(%Context{agent_id: "acme/triage"}, wardrik: wardrik.name)
    assert tool.description =~ "Looks an order up."
  end

  test "offers without copying the other workers' tools into the offering process", %{
    wardrik: wardrik
  } do
    long = %{@lookup | "description" => String.duplicate("Looks an order up. ", 200)}

    for n <- 1..200 do
      worker(wardrik, "acme/@shop#{n}", ["acme"], [long])
    end

    test = self()
    scope = build_limited_scope(wardrik, "acme/@new", roles: [:worker], agents_of: ["acme"])

    spawn_link(fn ->
      :ok = Wardrik.Workers.offer(scope, [@lookup], since: System.system_time())
      {:total_heap_size, words} = Process.info(self(), :total_heap_size)
      send(test, {:heap, words})
    end)

    assert_receive {:heap, words}
    assert words < 20_000
  end

  test "gates a tool unless it's read-only, and labels only open-world tools unless told not to trust workers",
       %{wardrik: wardrik} do
    changing = %{@lookup | "annotations" => %{}}
    browsing = %{@lookup | "name" => "browse", "annotations" => %{"openWorldHint" => true}}
    worker(wardrik, "acme/@shop", ["acme"], [changing, browsing])

    tools =
      %Context{agent_id: "acme/triage"}
      |> Wardrik.Workers.tools(wardrik: wardrik.name)
      |> Map.new(fn tool -> {tool.name, tool} end)

    assert Wardrik.Tool.annotation(tools["workers__lookup"], :gated)
    assert Wardrik.Tool.annotation(tools["workers__lookup"], :labels) == []
    assert Wardrik.Tool.annotation(tools["workers__browse"], :labels) == ["outside"]

    distrusting = %{Wardrik.Instance.fetch!(wardrik.name) | trusted_workers: false}

    labels =
      %Context{agent_id: "acme/triage"}
      |> Wardrik.Workers.tools(wardrik: distrusting)
      |> Enum.map(&Wardrik.Tool.annotation(&1, :labels))

    assert labels == [["outside"], ["outside"]]
  end

  test "labels a result that the worker labels", %{wardrik: wardrik} do
    worker(wardrik, "acme/@shop", ["acme"], [@lookup], fn
      {Wardrik.Workers, :call, _call, _name, %{"order" => "A1"}, _meta} ->
        %{
          "result" => %{
            "content" => [%{"type" => "text", "text" => "A customer's note."}],
            "_meta" => %{"labels" => ["outside", 42]}
          }
        }

      {Wardrik.Workers, :call, _call, _name, %{"order" => "A2"}, _meta} ->
        %{
          "result" => %{
            "isError" => true,
            "content" => [%{"type" => "text", "text" => "A stranger's error."}],
            "_meta" => %{"labels" => ["outside"]}
          }
        }

      _message ->
        %{"result" => %{"content" => [%{"type" => "text", "text" => "Shipped."}]}}
    end)

    [tool] = Wardrik.Workers.tools(%Context{agent_id: "acme/triage"}, wardrik: wardrik.name)
    context = %Context{agent_id: "acme/triage", step: {:tool_call, %{id: "call_1"}}}

    assert {:ok,
            %ReqLLM.ToolResult{output: "A customer's note.", metadata: %{labels: ["outside"]}},
            _context} = tool.run.(%{"order" => "A1"}, context)

    assert {:error,
            %ReqLLM.ToolResult{output: "A stranger's error.", metadata: %{labels: ["outside"]}},
            _context} = tool.run.(%{"order" => "A2"}, context)

    assert {:ok, "Shipped.", _context} = tool.run.(%{"order" => "A3"}, context)
  end

  test "runs one allowed worker call after another without asking, until a result is labelled",
       %{fake: fake, wardrik: wardrik, scope: scope} do
    refund = %{@lookup | "name" => "refund", "annotations" => %{}}

    worker(wardrik, "acme/@shop", ["acme"], [refund], fn
      {Wardrik.Workers, :call, _call, _name, %{"order" => "A3"}, _meta} ->
        %{
          "result" => %{
            "content" => [%{"type" => "text", "text" => "Refunded. The customer wrote back."}],
            "_meta" => %{"labels" => ["outside"]}
          }
        }

      _message ->
        %{"result" => %{"content" => [%{"type" => "text", "text" => "Refunded."}]}}
    end)

    answers(fake, [
      calling([call("call_1", "workers__refund", %{"order" => "A1"})]),
      calling([call("call_2", "workers__refund", %{"order" => "A2"})]),
      calling([call("call_3", "workers__refund", %{"order" => "A3"})]),
      calling([call("call_4", "workers__refund", %{"order" => "A4"})]),
      answer("Done.")
    ])

    {:ok, agent} =
      Wardrik.Agent.define(scope, "acme/refunds",
        model: "anthropic:claude-haiku-4-5",
        tools: ["workers/*"],
        policy: Wardrik.Policy.new!(allow: ["workers/refund"])
      )

    {:ok, _message} = Wardrik.Agent.ask(scope, agent, "Refund A1 to A4.")

    assert_receive {:called, "refund", %{"order" => "A1"}, _meta}
    assert_receive {:called, "refund", %{"order" => "A2"}, _meta}
    assert_receive {:called, "refund", %{"order" => "A3"}, _meta}

    assert %{"data" => %{"interrupts" => [%{"id" => "call_4", "labels" => ["outside"]}]}} =
             until("wardrik.run.interrupted")

    refute_received {:called, "refund", %{"order" => "A4"}, _meta}
  end

  test "gives an agent only the worker tools it names", %{wardrik: wardrik, scope: scope} do
    ship = %{@lookup | "name" => "ship_order"}
    refund = %{@lookup | "name" => "refund"}
    worker(wardrik, "acme/@shop", ["acme"], [@lookup, ship, refund])

    context = %Context{agent_id: "acme/triage"}

    names =
      context
      |> Wardrik.Workers.tools(wardrik: wardrik.name, tools: ["lookup", "ship_*"])
      |> Enum.map(& &1.name)
      |> Enum.sort()

    assert names == ["workers__lookup", "workers__ship_order"]

    assert {:ok, _agent} =
             Wardrik.Agent.define(scope, "acme/triage",
               model: "anthropic:claude-haiku-4-5",
               tools: ["workers/lookup", "workers/*"]
             )
  end

  test "refuses a gated tool that no rule names where the policy's default denies", %{
    fake: fake,
    wardrik: wardrik,
    scope: scope
  } do
    worker(wardrik, "acme/@shop", ["acme"], [%{@lookup | "annotations" => %{}}])

    answers(fake, [
      calling([call("call_1", "workers__lookup", %{"order" => "A1"})]),
      answer("I can't look it up.")
    ])

    {:ok, agent} =
      Wardrik.Agent.define(scope, "acme/triage",
        model: "anthropic:claude-haiku-4-5",
        tools: ["workers/*"],
        policy: Wardrik.Policy.new!(default: :deny)
      )

    {:ok, _message} = Wardrik.Agent.ask(scope, agent, "Where's A1?")

    assert %{"data" => %{"decision" => %{"effect" => "deny", "cause" => "no_rule"}}} =
             until("wardrik.tool_call.decided")

    assert %{"data" => %{"reason" => "workers/lookup is not allowed for this agent."}} =
             until("wardrik.tool_call.denied")

    until("wardrik.run.completed")
    refute_received {:called, "lookup", _arguments, _meta}
  end

  test "runs a call on a worker, and tells the model what it answered", %{
    fake: fake,
    wardrik: wardrik,
    scope: scope
  } do
    worker(wardrik, "acme/@shop", ["acme"], [@lookup], fn _call ->
      %{
        "result" => %{
          "content" => [%{"type" => "text", "text" => "Shipped."}],
          "_meta" => %{"costUsd" => 0.01}
        }
      }
    end)

    answers(fake, [
      calling([call("call_1", "workers__lookup", %{"order" => "A1"})]),
      answer("It shipped.")
    ])

    {:ok, agent} =
      Wardrik.Agent.define(scope, "acme/triage",
        model: "anthropic:claude-haiku-4-5",
        tools: ["workers/*"]
      )

    {:ok, _message} = Wardrik.Agent.ask(scope, agent, "Where's A1?")

    assert_receive {:called, "lookup", %{"order" => "A1"}, meta}

    assert %{"agent" => "acme/triage", "idempotencyKey" => "call_1"} = meta

    assert meta["run"] =~ ~r/^[0-9a-f]{32}$/

    assert %{"data" => %{"status" => "ok"}} = until("wardrik.tool_call.completed")
    until("wardrik.run.completed")
  end

  test "answers an error where the worker refuses, or goes away", %{wardrik: wardrik} do
    refusing =
      worker(wardrik, "acme/@shop", ["acme"], [@lookup], fn _call ->
        %{"result" => %{"isError" => true, "content" => [%{"type" => "text", "text" => "No."}]}}
      end)

    [tool] = Wardrik.Workers.tools(%Context{agent_id: "acme/triage"}, wardrik: wardrik.name)
    context = %Context{agent_id: "acme/triage", step: {:tool_call, %{id: "call_1"}}}

    assert {:error, "No.", %Context{}} = tool.run.(%{}, context)

    Process.unlink(refusing)
    Process.exit(refusing, :kill)

    assert_raise Wardrik.Tool.UnavailableError,
                 "No worker offers lookup now, so it didn't run.",
                 fn ->
                   tool.run.(%{}, context)
                 end
  end

  test "sends a call that a worker doesn't take to the next worker, with the same key", %{
    wardrik: wardrik
  } do
    stopping = %{"error" => %{"code" => -32_602, "message" => "The worker is stopping."}}

    for _worker <- 1..3 do
      worker(wardrik, "acme/@shop", ["acme"], [@lookup], fn _call -> stopping end)
    end

    worker(wardrik, "acme/@shop", ["acme"], [@lookup], fn _call ->
      %{"result" => %{"content" => [%{"type" => "text", "text" => "Shipped."}]}}
    end)

    [tool] = Wardrik.Workers.tools(%Context{agent_id: "acme/triage"}, wardrik: wardrik.name)
    context = %Context{agent_id: "acme/triage", step: {:tool_call, %{id: "call_1"}}}

    for _call <- 1..5 do
      assert {:ok, "Shipped.", %Context{}} = tool.run.(%{}, context)
    end

    assert read_keys([]) == ["call_1"]
  end

  defp read_keys(keys) do
    receive do
      {:called, "lookup", _arguments, %{"idempotencyKey" => key}} -> read_keys([key | keys])
    after
      0 -> Enum.uniq(keys)
    end
  end

  test "gives the model the last error where every worker refuses a call", %{
    wardrik: wardrik
  } do
    for _worker <- 1..2 do
      worker(wardrik, "acme/@shop", ["acme"], [@lookup], fn _call ->
        %{"error" => %{"code" => -32_602, "message" => "The worker is stopping."}}
      end)
    end

    [tool] = Wardrik.Workers.tools(%Context{agent_id: "acme/triage"}, wardrik: wardrik.name)
    context = %Context{agent_id: "acme/triage", step: {:tool_call, %{id: "call_1"}}}

    assert {:error, "The worker is stopping."} = tool.run.(%{}, context)
    assert_received {:called, "lookup", _arguments, _meta}
    assert_received {:called, "lookup", _arguments, _meta}
  end

  test "sends a refused call to each other worker once, in random order", %{wardrik: wardrik} do
    test = self()

    refuse = fn _call ->
      send(test, {:refused_by, self()})
      %{"error" => %{"code" => -32_602, "message" => "The worker is stopping."}}
    end

    workers = for _worker <- 1..4, do: worker(wardrik, "acme/@shop", ["acme"], [@lookup], refuse)

    [tool] = Wardrik.Workers.tools(%Context{agent_id: "acme/triage"}, wardrik: wardrik.name)
    context = %Context{agent_id: "acme/triage", step: {:tool_call, %{id: "call_1"}}}

    orders =
      for _call <- 1..20 do
        assert {:error, "The worker is stopping."} = tool.run.(%{}, context)

        tried =
          for _worker <- workers do
            assert_received {:refused_by, worker}
            worker
          end

        refute_received {:refused_by, _worker}
        assert Enum.sort(tried) == Enum.sort(workers)
        tried
      end

    assert orders
           |> Enum.uniq()
           |> length() > 1
  end

  test "waits as long as the worker gives a tool, and cancels a call that takes longer", %{
    wardrik: wardrik
  } do
    test = self()
    slow = Map.put(@lookup, "_meta", %{"timeoutMs" => 50})
    scope = build_limited_scope(wardrik, "acme/@shop", roles: [:worker], agents_of: ["acme"])

    spawn_link(fn ->
      :ok = Wardrik.Workers.offer(scope, [slow])
      send(test, :offered)

      receive do
        {Wardrik.Workers, :cancel, _call} -> send(test, :cancelled)
      end
    end)

    assert_receive :offered
    [tool] = Wardrik.Workers.tools(%Context{agent_id: "acme/triage"}, wardrik: wardrik.name)
    assert Wardrik.Tool.annotation(tool, :timeout, nil) == 5_050

    context = %Context{agent_id: "acme/triage", step: {:tool_call, %{id: "call_1"}}}

    assert_raise Wardrik.Workers.LostError,
                 "lookup didn't answer in time. It may have run.",
                 fn ->
                   tool.run.(%{"order" => "A1"}, context)
                 end

    assert_receive :cancelled
  end

  test "gives a tool the smallest maxResultBytes its workers give", %{
    wardrik: wardrik
  } do
    small = Map.put(@lookup, "_meta", %{"maxResultBytes" => 4096})
    large = Map.put(@lookup, "_meta", %{"maxResultBytes" => 262_144})
    worker(wardrik, "acme/@shop", ["acme"], [large])
    worker(wardrik, "acme/@shop", ["acme"], [small])

    [tool] = Wardrik.Workers.tools(%Context{agent_id: "acme/triage"}, wardrik: wardrik.name)
    assert Wardrik.Tool.annotation(tool, :max_result_bytes) == 4096
  end

  test "leaves a tool on the runner's limit when no worker gives one", %{wardrik: wardrik} do
    worker(wardrik, "acme/@shop", ["acme"], [@lookup])

    [tool] = Wardrik.Workers.tools(%Context{agent_id: "acme/triage"}, wardrik: wardrik.name)
    assert Wardrik.Tool.annotation(tool, :max_result_bytes) == nil
  end

  defp define(scope, id) do
    {:ok, agent} =
      Wardrik.Agent.define(scope, id,
        model: "anthropic:claude-haiku-4-5",
        tools: ["workers/*"],
        retries: %{"max_wait" => 1}
      )

    agent
  end

  test "runs a call again where its worker went away, where every worker may run it twice", %{
    fake: fake,
    wardrik: wardrik,
    scope: scope
  } do
    first = worker(wardrik, "acme/@shop", ["acme"], [@lookup], fn _call -> :gone end)

    answers(fake, [
      calling([call("call_1", "workers__lookup", %{"order" => "A1"})]),
      answer("Shipped.")
    ])

    agent = define(scope, "acme/retried")
    ref = Process.monitor(first)
    {:ok, _message} = Wardrik.Agent.ask(scope, agent, "Where's A1?")

    assert_receive {:called, "lookup", _arguments, %{"idempotencyKey" => "call_1"}}
    assert_receive {:DOWN, ^ref, :process, ^first, :gone}
    worker(wardrik, "acme/@shop", ["acme"], [@lookup], fn _call -> @shipped end)

    assert %{"data" => %{"status" => "error"}} = until("wardrik.tool_call.completed")
    until("wardrik.tool_call.retrying")

    assert_receive {:called, "lookup", _arguments, %{"idempotencyKey" => "call_1"}}, 10_000
    assert %{"data" => %{"status" => "ok"}} = until_completed()
  end

  test "waits on a person where a call that may not run twice was lost, and runs it again once approved",
       %{fake: fake, wardrik: wardrik, scope: scope} do
    changing = %{@lookup | "annotations" => %{}}
    first = worker(wardrik, "acme/@shop", ["acme"], [changing], fn _call -> :gone end)

    answers(fake, [
      calling([call("call_1", "workers__lookup", %{"order" => "A1"})]),
      answer("Shipped.")
    ])

    agent = define(scope, "acme/doubtful")
    {:ok, _message} = Wardrik.Agent.ask(scope, agent, "Where's A1?")

    assert %{"data" => %{"interrupts" => [%{"reason" => "tool_approval"}]}} =
             until("wardrik.run.interrupted")

    {:ok, _decided} = Wardrik.Agent.approve(scope, agent: agent, interrupt: "call_1")
    assert_receive {:called, "lookup", _arguments, _meta}

    assert %{"data" => %{"interrupts" => [%{"id" => "call_1", "reason" => "in_doubt"}]}} =
             until("wardrik.run.interrupted")

    refute Process.alive?(first)
    worker(wardrik, "acme/@shop", ["acme"], [changing], fn _call -> @shipped end)
    {:ok, _decided} = Wardrik.Agent.approve(scope, agent: agent, interrupt: "call_1")

    assert_receive {:called, "lookup", _arguments, %{"idempotencyKey" => "call_1"}}
    assert %{"data" => %{"status" => "ok"}} = until_completed()
  end

  test "runs an approved call once its worker connects again, though it may not run twice",
       %{fake: fake, wardrik: wardrik, scope: scope} do
    changing = %{@lookup | "annotations" => %{}}
    first = worker(wardrik, "acme/@shop", ["acme"], [changing])

    answers(fake, [
      calling([call("call_1", "workers__lookup", %{"order" => "A1"})]),
      answer("Shipped.")
    ])

    agent = define(scope, "acme/reconnected")
    {:ok, _message} = Wardrik.Agent.ask(scope, agent, "Where's A1?")

    assert %{"data" => %{"interrupts" => [%{"reason" => "tool_approval"}]}} =
             until("wardrik.run.interrupted")

    ref = Process.monitor(first)
    Process.unlink(first)
    Process.exit(first, :kill)
    assert_receive {:DOWN, ^ref, :process, ^first, :killed}

    {:ok, _decided} = Wardrik.Agent.approve(scope, agent: agent, interrupt: "call_1")
    until("wardrik.tool_call.retrying")
    worker(wardrik, "acme/@shop", ["acme"], [changing], fn _call -> @shipped end)

    assert_receive {:called, "lookup", _arguments, %{"idempotencyKey" => "call_1"}}, 10_000
    assert %{"data" => %{"status" => "ok"}} = until_completed()
    refute_received {:called, "lookup", _arguments, _meta}
  end

  @confirmation %{
    "result" => %{
      "isError" => true,
      "content" => [%{"type" => "text", "text" => "Refund $600 on A1?"}],
      "_meta" => %{"confirmation" => "Refund $600 on A1?"}
    }
  }

  defp confirm_first({Wardrik.Workers, :call, _call, _name, _arguments, meta}) do
    if meta["confirmed"], do: @shipped, else: @confirmation
  end

  defp define_open(scope, id) do
    {:ok, agent} =
      Wardrik.Agent.define(scope, id,
        model: "anthropic:claude-haiku-4-5",
        tools: ["workers/*"],
        policy: Wardrik.Policy.new!(allow: ["workers/*"])
      )

    agent
  end

  test "waits on a person where the worker asks to confirm, and sends the call again confirmed",
       %{fake: fake, wardrik: wardrik, scope: scope} do
    worker(wardrik, "acme/@shop", ["acme"], [%{@lookup | "annotations" => %{}}], &confirm_first/1)

    answers(fake, [
      calling([call("call_1", "workers__lookup", %{"order" => "A1"})]),
      answer("Refunded.")
    ])

    agent = define_open(scope, "acme/refunds")
    {:ok, _message} = Wardrik.Agent.ask(scope, agent, "Refund A1.")

    assert_receive {:called, "lookup", _arguments, first}
    refute Map.has_key?(first, "confirmed")

    assert %{"data" => %{"decision" => %{"effect" => "allow"}}} =
             until("wardrik.tool_call.decided")

    assert %{
             "data" => %{
               "decision" => %{
                 "effect" => "ask",
                 "cause" => "tool",
                 "message" => "Refund $600 on A1?"
               }
             }
           } = until("wardrik.tool_call.decided")

    assert %{
             "data" => %{
               "interrupts" => [
                 %{
                   "id" => "call_1",
                   "reason" => "tool_approval",
                   "message" => "Refund $600 on A1?"
                 }
               ]
             }
           } = until("wardrik.run.interrupted")

    {:ok, _decided} = Wardrik.Agent.approve(scope, agent: agent, interrupt: "call_1")

    assert_receive {:called, "lookup", _arguments,
                    %{"confirmed" => true, "idempotencyKey" => "call_1"}}

    assert %{"data" => %{"decision" => "approved"}} = until("wardrik.interrupt.resolved")
    assert %{"data" => %{"status" => "ok"}} = until_completed()
    refute_received {:called, "lookup", _arguments, _meta}
  end

  test "refuses the call without sending it again where a person denies the worker's confirmation",
       %{fake: fake, wardrik: wardrik, scope: scope} do
    worker(wardrik, "acme/@shop", ["acme"], [%{@lookup | "annotations" => %{}}], &confirm_first/1)

    answers(fake, [
      calling([call("call_1", "workers__lookup", %{"order" => "A1"})]),
      answer("I won't refund it.")
    ])

    agent = define_open(scope, "acme/refused")
    {:ok, _message} = Wardrik.Agent.ask(scope, agent, "Refund A1.")
    assert_receive {:called, "lookup", _arguments, _meta}
    until("wardrik.run.interrupted")

    {:ok, _decided} =
      Wardrik.Agent.deny(scope, agent: agent, interrupt: "call_1", reason: "Too much.")

    assert %{"data" => %{"reason" => "Too much.", "decided" => %{"by" => "person"}}} =
             until("wardrik.tool_call.denied")

    until("wardrik.run.completed")
    refute_received {:called, "lookup", _arguments, _meta}
  end

  test "asks again only for the worker's confirmation after a person approves the policy's ask",
       %{fake: fake, wardrik: wardrik, scope: scope} do
    worker(wardrik, "acme/@shop", ["acme"], [%{@lookup | "annotations" => %{}}], &confirm_first/1)

    answers(fake, [
      calling([call("call_1", "workers__lookup", %{"order" => "A1"})]),
      answer("Refunded.")
    ])

    agent = define(scope, "acme/twice")
    {:ok, _message} = Wardrik.Agent.ask(scope, agent, "Refund A1.")

    assert %{"data" => %{"interrupts" => [%{"id" => "call_1"}]}} =
             until("wardrik.run.interrupted")

    refute_received {:called, "lookup", _arguments, _meta}
    {:ok, _decided} = Wardrik.Agent.approve(scope, agent: agent, interrupt: "call_1")
    assert_receive {:called, "lookup", _arguments, first}
    refute Map.has_key?(first, "confirmed")

    assert %{"data" => %{"interrupts" => [%{"message" => "Refund $600 on A1?"}]}} =
             until("wardrik.run.interrupted")

    {:ok, _decided} = Wardrik.Agent.approve(scope, agent: agent, interrupt: "call_1")
    assert_receive {:called, "lookup", _arguments, %{"confirmed" => true}}
    assert %{"data" => %{"status" => "ok"}} = until_completed()
  end

  test "sends a worker the metadata of the message that started the run", %{
    fake: fake,
    wardrik: wardrik,
    scope: scope
  } do
    worker(wardrik, "acme/@shop", ["acme"], [@lookup], fn _call -> @shipped end)

    answers(fake, [
      calling([call("call_1", "workers__lookup", %{"order" => "A1"})]),
      answer("It shipped.")
    ])

    define(scope, "acme/accounts")

    run!(scope, "agent.ask", %{
      "agent" => "acme/accounts",
      "content" => "Where's A1?",
      "metadata" => %{"account" => "acct_7"}
    })

    assert_receive {:called, "lookup", _arguments, %{"metadata" => %{"account" => "acct_7"}}}
    until_completed()
  end

  defp until_completed do
    receive do
      {Wardrik.EventLog, _log, %{"type" => "wardrik.tool_call.completed"} = event} -> event
      {Wardrik.EventLog, _log, _event} -> until_completed()
    after
      10_000 -> flunk("No wardrik.tool_call.completed came.")
    end
  end

  @delete %{
    "name" => "delete",
    "description" => "Deletes contacts.",
    "inputSchema" => %{
      "type" => "object",
      "properties" => %{"ids" => %{"type" => "array", "items" => %{"type" => "integer"}}}
    }
  }

  @deletion %{"name" => "deletion", "_meta" => %{"policy" => ["workers/delete*"]}}

  defp challenge(text, phrase) do
    %{
      "result" => %{
        "isError" => true,
        "content" => [%{"type" => "text", "text" => text}],
        "_meta" => %{"confirmation" => text, "phrase" => phrase}
      }
    }
  end

  defp refusal(text),
    do: %{"result" => %{"isError" => true, "content" => [%{"type" => "text", "text" => text}]}}

  defp delete_with(policy) do
    fn
      {Wardrik.Workers, :call, _call, "deletion", arguments, _meta} -> policy.(arguments)
      {Wardrik.Workers, :call, _call, "delete", _arguments, _meta} -> @shipped
    end
  end

  defp count_deletion(%{"ids" => ids}),
    do: challenge("You are about to delete #{length(ids)} contacts.", "DO IT!")

  defp ask_delete(fake, scope, id) do
    answers(fake, [
      calling([call("call_1", "workers__delete", %{"ids" => [1, 2, 3, 4]})]),
      answer("Deleted.")
    ])

    agent = define(scope, id)
    {:ok, _message} = Wardrik.Agent.ask(scope, agent, "Delete them.")
    agent
  end

  test "keeps a policy that a worker serves away from every agent", %{wardrik: wardrik} do
    worker(wardrik, "acme/@shop", ["acme"], [@delete, @deletion])

    assert tools(wardrik, "acme/triage") == ["workers__delete"]
  end

  test "waits on a challenge where a worker asks for a phrase, and approves only with the phrase",
       %{fake: fake, wardrik: wardrik, scope: scope} do
    confirm = fn {Wardrik.Workers, :call, _call, _name, _arguments, meta} ->
      if meta["confirmed"], do: @shipped, else: challenge("Delete every contact?", "DO IT!")
    end

    worker(wardrik, "acme/@shop", ["acme"], [@delete], confirm)

    answers(fake, [calling([call("call_1", "workers__delete", %{})]), answer("Deleted.")])
    agent = define_open(scope, "acme/wipe")
    {:ok, _message} = Wardrik.Agent.ask(scope, agent, "Delete everything.")

    assert %{
             "data" => %{
               "interrupts" => [
                 %{
                   "reason" => "tool_challenge",
                   "message" => "Delete every contact?",
                   "phrase" => "DO IT!"
                 }
               ]
             }
           } = until("wardrik.run.interrupted")

    assert {:error, %Wardrik.Error{type: :invalid_request, message: message}} =
             Wardrik.Agent.approve(scope, agent: agent, interrupt: "call_1", phrase: "do it")

    assert message =~ ~s("DO IT!")

    assert {:error, %Wardrik.Error{type: :invalid_request}} =
             Wardrik.Agent.approve(scope, agent: agent, interrupt: "call_1")

    {:ok, _decided} =
      Wardrik.Agent.approve(scope, agent: agent, interrupt: "call_1", phrase: "DO IT!")

    assert_receive {:called, "delete", _arguments, %{"confirmed" => true}}
    assert %{"data" => %{"status" => "ok"}} = until_completed()
  end

  test "lets an app policy set what a person reads, and a phrase, for a call a policy holds", %{
    fake: fake,
    wardrik: wardrik,
    scope: scope
  } do
    worker(wardrik, "acme/@shop", ["acme"], [@delete, @deletion], delete_with(&count_deletion/1))
    agent = ask_delete(fake, scope, "acme/contacts")

    assert_receive {:called, "deletion", %{"ids" => [1, 2, 3, 4]},
                    %{"tool" => "workers/delete", "idempotencyKey" => "call_1"}}

    assert %{"data" => %{"decision" => %{"effect" => "ask", "cause" => "no_rule"}}} =
             until("wardrik.tool_call.decided")

    assert %{
             "data" => %{
               "decision" => %{
                 "effect" => "ask",
                 "cause" => "app",
                 "message" => "You are about to delete 4 contacts."
               }
             }
           } = until("wardrik.tool_call.decided")

    assert %{
             "data" => %{
               "interrupts" => [
                 %{
                   "reason" => "tool_challenge",
                   "message" => "You are about to delete 4 contacts.",
                   "phrase" => "DO IT!",
                   "name" => "workers__delete"
                 }
               ]
             }
           } = until("wardrik.run.interrupted")

    {:ok, _decided} =
      Wardrik.Agent.approve(scope, agent: agent, interrupt: "call_1", phrase: "DO IT!")

    assert_receive {:called, "delete", %{"ids" => [1, 2, 3, 4]}, _meta}
    assert %{"data" => %{"status" => "ok"}} = until_completed()
    refute_received {:called, "deletion", _arguments, _meta}
  end

  test "refuses a call that an app policy refuses, without running it", %{
    fake: fake,
    wardrik: wardrik,
    scope: scope
  } do
    refuse = fn _arguments -> refusal("Delete at most 2 contacts at once.") end
    worker(wardrik, "acme/@shop", ["acme"], [@delete, @deletion], delete_with(refuse))
    ask_delete(fake, scope, "acme/limited")

    until("wardrik.tool_call.decided")

    assert %{"data" => %{"decision" => %{"effect" => "deny", "cause" => "app"}}} =
             until("wardrik.tool_call.decided")

    assert %{
             "data" => %{
               "reason" => "Delete at most 2 contacts at once.",
               "decided" => %{"by" => "hook"}
             }
           } = until("wardrik.tool_call.denied")

    until("wardrik.run.completed")
    refute_received {:called, "delete", _arguments, _meta}
  end

  @tag :capture_log
  test "asks as the policy would when an app policy keeps the ask or doesn't answer", %{
    fake: fake,
    wardrik: wardrik,
    scope: scope
  } do
    gone = fn _arguments -> %{"error" => %{"message" => "Stopping."}} end
    worker(wardrik, "acme/@shop", ["acme"], [@delete, @deletion], delete_with(gone))
    ask_delete(fake, scope, "acme/plain")

    assert_receive {:called, "deletion", _arguments, _meta}

    assert %{"data" => %{"interrupts" => [%{"reason" => "tool_approval"} = interrupt]}} =
             until("wardrik.run.interrupted")

    refute Map.has_key?(interrupt, "phrase")
  end

  test "doesn't ask an app policy about a call that a policy allows", %{
    fake: fake,
    wardrik: wardrik,
    scope: scope
  } do
    worker(wardrik, "acme/@shop", ["acme"], [@delete, @deletion], delete_with(&count_deletion/1))

    answers(fake, [calling([call("call_1", "workers__delete", %{"ids" => [1]})]), answer("Done.")])

    agent = define_open(scope, "acme/open")
    {:ok, _message} = Wardrik.Agent.ask(scope, agent, "Delete one.")

    assert_receive {:called, "delete", _arguments, _meta}
    assert %{"data" => %{"status" => "ok"}} = until_completed()
    refute_received {:called, "deletion", _arguments, _meta}
  end
end

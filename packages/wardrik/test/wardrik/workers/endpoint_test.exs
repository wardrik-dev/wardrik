defmodule Wardrik.Workers.EndpointTest.App do
  @moduledoc """
  An app that serves tools at a URL. It checks each request's signature against the secrets the
  test gives it, tells the test what it got, and answers by tool name.
  """
  @behaviour Plug

  alias Wardrik.Triggers.Webhook

  @impl Plug
  def init(opts), do: opts

  @impl Plug
  def call(conn, %{test: test, state: state}) do
    {:ok, body, conn} = Plug.Conn.read_body(conn)
    headers = Map.new(conn.req_headers)
    %{secrets: secrets, tools: tools} = Agent.get(state, & &1)

    verified =
      Enum.any?(secrets, fn secret ->
        Webhook.verify(%{body: body, headers: headers},
          verify: :standard,
          secret: secret,
          now: DateTime.utc_now()
        ) == :ok
      end)

    message = JSON.decode!(body)
    send(test, {:request, message, headers})

    if verified,
      do: answer(conn, message, tools, test),
      else: Plug.Conn.send_resp(conn, 401, "")
  end

  defp answer(conn, %{"method" => "tools/list", "id" => id, "params" => params}, tools, _test) do
    page = Map.get(params, "cursor", "0")
    {listed, next} = page_tools(tools, page)
    result = if next, do: %{"tools" => listed, "nextCursor" => next}, else: %{"tools" => listed}
    json(conn, 200, %{"jsonrpc" => "2.0", "id" => id, "result" => result})
  end

  defp answer(conn, %{"method" => "tools/call", "id" => id, "params" => params}, _tools, test),
    do: run(conn, params["name"], id, params, test)

  defp page_tools([first, second, _third | _rest], "0"), do: {[first, second], "2"}
  defp page_tools(tools, "2"), do: {Enum.drop(tools, 2), nil}
  defp page_tools(tools, _page), do: {tools, nil}

  defp run(conn, "lookup", id, params, _test) do
    text = "Order #{params["arguments"]["order"]} for #{params["_meta"]["principal"]}."
    json(conn, 200, result(id, %{"content" => [%{"type" => "text", "text" => text}]}))
  end

  defp run(conn, "refund", id, %{"_meta" => %{"confirmed" => true}}, _test),
    do: json(conn, 200, result(id, %{"content" => [%{"type" => "text", "text" => "Refunded."}]}))

  defp run(conn, "refund", id, _params, _test) do
    confirm = %{"isError" => true, "content" => [], "_meta" => %{"confirmation" => "Refund A1?"}}
    json(conn, 200, result(id, confirm))
  end

  defp run(conn, "busy", _id, _params, _test), do: Plug.Conn.send_resp(conn, 503, "")
  defp run(conn, "broken" <> _read, _id, _params, _test), do: Plug.Conn.send_resp(conn, 500, "")
  defp run(conn, "forbidden", _id, _params, _test), do: Plug.Conn.send_resp(conn, 403, "")
  defp run(conn, "garbled", _id, _params, _test), do: Plug.Conn.send_resp(conn, 200, "hello")

  defp run(_conn, "dropped", _id, _params, _test), do: Process.exit(self(), :kill)

  defp run(conn, "slow", id, _params, test) do
    send(test, {:slow, self()})

    receive do
      :release -> json(conn, 200, result(id, %{"content" => []}))
    end
  end

  defp run(conn, _unknown, id, _params, _test) do
    error = %{"code" => -32_602, "message" => "Unknown tool"}
    json(conn, 200, %{"jsonrpc" => "2.0", "id" => id, "error" => error})
  end

  defp result(id, result), do: %{"jsonrpc" => "2.0", "id" => id, "result" => result}

  defp json(conn, status, body) do
    conn
    |> Plug.Conn.put_resp_content_type("application/json")
    |> Plug.Conn.send_resp(status, JSON.encode!(body))
  end
end

defmodule Wardrik.Workers.EndpointTest do
  use ExUnit.Case, async: true

  import Wardrik.Test.LLM
  import Wardrik.Test.Wardrik, only: [build_limited_scope: 3, seal: 3, until: 1, maria: 0]

  alias Wardrik.Context
  alias Wardrik.Tool.UnavailableError
  alias Wardrik.Workers.Endpoint
  alias Wardrik.Workers.EndpointTest.App
  alias Wardrik.Workers.LostError

  @new "whsec_" <> Base.encode64("the new secret, 32 bytes long...")
  @old "whsec_" <> Base.encode64("the old secret, 32 bytes long...")

  @lookup %{
    "name" => "lookup",
    "description" => "Looks an order up.",
    "inputSchema" => %{"type" => "object", "properties" => %{"order" => %{"type" => "string"}}},
    "annotations" => %{"readOnlyHint" => true}
  }

  defp tool(name, annotations \\ %{}),
    do: %{@lookup | "name" => name, "annotations" => annotations}

  defp start_app(tools, secrets) do
    {:ok, state} = Agent.start_link(fn -> %{tools: tools, secrets: secrets} end)

    server =
      start_supervised!(
        {Bandit,
         plug: {App, %{test: self(), state: state}},
         ip: :loopback,
         port: 0,
         thousand_island_options: [transport_options: [reuseport: true]]},
        id: :app
      )

    {:ok, {_ip, port}} = ThousandIsland.listener_info(server)
    %{url: "http://localhost:#{port}/wardrik/tools", state: state}
  end

  defp reserve_port(url) do
    {:ok, socket} = :socket.open(:inet, :stream)
    :ok = :socket.setopt(socket, {:socket, :reuseport}, true)
    :ok = :socket.bind(socket, %{family: :inet, addr: :loopback, port: URI.parse(url).port})
    on_exit(fn -> :socket.close(socket) end)
  end

  defp start_wardrik(context, workers, opts) do
    name = :"wardrik #{context.test}"
    store_name = :"store #{context.test}"
    store = Wardrik.Test.Store.new(store_name)
    {fake, endpoints} = Wardrik.Test.Model.start()
    Process.put(:fake, fake)

    wardrik =
      Wardrik.new(
        [
          authorizer: {Wardrik.Test.Allow, []},
          resolver: {Wardrik.Test.Owned, name},
          name: name,
          store: store,
          deployment: "test",
          endpoints: endpoints,
          workers: workers
        ] ++ opts
      )

    start_supervised!({Wardrik.Store, store})
    start_supervised!({Wardrik, wardrik})
    wardrik
  end

  defp scope(name),
    do: build_limited_scope(name, "acme/@shop", roles: [:worker], agents_of: ["acme"])

  defp shop(context, url, secret, opts \\ []) do
    name = :"wardrik #{context.test}"
    workers = [shop: [url: url, secret: secret, scope: scope(name)]]
    start_wardrik(context, workers, opts)
  end

  defp read_offer(wardrik) do
    %Context{agent_id: "acme/triage"}
    |> Wardrik.Workers.tools(wardrik: wardrik.name)
    |> Map.new(fn tool -> {tool.name, tool} end)
  end

  defp offers?(wardrik, name) do
    wardrik
    |> read_offer()
    |> Map.has_key?(name)
  end

  defp until_listed(wardrik) do
    [endpoint] = Wardrik.Instance.fetch!(wardrik.name).workers
    _barrier = Endpoint.list(wardrik.name)

    endpoint
    |> Endpoint.tasks()
    |> Task.Supervisor.children()
    |> await_tasks(wardrik)
  end

  defp await_tasks([], wardrik), do: Endpoint.list(wardrik.name)

  defp await_tasks(tasks, wardrik) do
    for task <- tasks do
      ref = Process.monitor(task)
      assert_receive {:DOWN, ^ref, :process, ^task, _reason}, 5_000
    end

    until_listed(wardrik)
  end

  defp context(id \\ "call_1"),
    do: %Context{agent_id: "acme/triage", step: {:tool_call, %{id: id}}}

  defp endpoint_pid(wardrik) do
    [endpoint] = Wardrik.Instance.fetch!(wardrik.name).workers

    shop = Module.concat(WorkerEndpoint, :shop)

    for part <- [Parts, Services, Workers, WorkerEndpoints, shop] do
      wardrik.name
      |> Module.concat(part)
      |> Supervisor.which_children()
    end

    endpoint
    |> Endpoint.name()
    |> Process.whereis()
  end

  test "lists the app's tools, page by page, and offers them to the agents its scope serves",
       context do
    tools = [@lookup, tool("refund"), tool("busy")]
    app = start_app(tools, [@new])
    wardrik = shop(context, app.url, @new)

    until_listed(wardrik)
    offered = read_offer(wardrik)

    names =
      offered
      |> Map.keys()
      |> Enum.sort()

    assert names == ~w(workers__busy workers__lookup workers__refund)

    [endpoint] = Wardrik.Instance.fetch!(wardrik.name).workers
    refute inspect(endpoint) =~ "whsec_"

    assert_receive {:request, %{"method" => "tools/list", "params" => %{"cursor" => "2"}}, _h}

    assert [%{name: :shop, url: url, tools: names, problem: nil}] = Endpoint.list(wardrik.name)
    assert url == app.url
    assert Enum.sort(names) == ~w(busy lookup refund)

    assert Wardrik.Workers.tools(%Context{agent_id: "rivals/triage"}, wardrik: wardrik.name) == []
  end

  test "signs each call with a new webhook-id and keeps the idempotency key", context do
    app = start_app([@lookup], [@new])
    wardrik = shop(context, app.url, @new)
    until_listed(wardrik)
    %{"workers__lookup" => lookup} = read_offer(wardrik)

    assert {:ok, "Order A1 for acme/@maria." <> _, _context} =
             lookup.run.(%{"order" => "A1"}, %{context() | principal: maria()})

    assert {:ok, _text, _context} = lookup.run.(%{"order" => "A1"}, context())

    assert_receive {:request, %{"method" => "tools/call", "params" => first}, first_headers}
    assert_receive {:request, %{"method" => "tools/call", "params" => second}, second_headers}

    assert first["_meta"]["idempotencyKey"] == "call_1"
    assert second["_meta"]["idempotencyKey"] == "call_1"
    assert first["_meta"]["agent"] == "acme/triage"
    assert first_headers["webhook-id"] != second_headers["webhook-id"]
    assert first_headers["webhook-signature"] =~ ~r/^v1,\S+$/
  end

  test "signs with every secret while one rotates, and any one of them verifies", context do
    app = start_app([@lookup], [@old])
    wardrik = shop(context, app.url, [@new, @old])
    until_listed(wardrik)
    %{"workers__lookup" => lookup} = read_offer(wardrik)

    assert {:ok, _text, _context} = lookup.run.(%{"order" => "A1"}, context())
    assert_receive {:request, %{"method" => "tools/call"}, headers}
    assert [_new, _old] = String.split(headers["webhook-signature"], " ")

    Agent.update(app.state, &%{&1 | secrets: [@new]})
    assert {:ok, _text, _context} = lookup.run.(%{"order" => "A1"}, context())

    Agent.update(app.state, &%{&1 | secrets: ["whsec_" <> Base.encode64("someone else's")]})

    assert {:error, "The tool worker's URL answered 401."} =
             lookup.run.(%{"order" => "A1"}, context())
  end

  test "reads a secret from the deployment's secrets, and lists again as the deployment reloads",
       context do
    app = start_app([@lookup], [@new])

    key =
      32
      |> :crypto.strong_rand_bytes()
      |> Base.encode64()

    wardrik = shop(context, app.url, {:secret, "SHOP_WORKER_SECRET"}, vault_keys: [key])

    assert [%{problem: "The deployment hasn't sealed" <> _, tools: []}] = until_listed(wardrik)
    refute_received {:request, _message, _headers}

    log =
      ExUnit.CaptureLog.capture_log(fn ->
        :ok = Endpoint.list_again(wardrik.name)
        until_listed(wardrik)
      end)

    assert [_before, _after] = String.split(log, "didn't list its tools")

    refute log =~ "isn't sealed"

    seal(wardrik, {"deployment", "SHOP_WORKER_SECRET"}, @new)
    admin = Wardrik.as(wardrik.name, %Wardrik.Principal{id: "deployment"})
    {:ok, %{"problems" => []}} = Wardrik.run(admin, "deployment.reload", %{})

    until_listed(wardrik)
    %{"workers__lookup" => lookup} = read_offer(wardrik)
    assert {:ok, _text, _context} = lookup.run.(%{"order" => "A1"}, context())
  end

  test "maps each HTTP answer to what happened to the call", context do
    tools = [
      tool("busy"),
      tool("broken"),
      tool("broken_read", %{"readOnlyHint" => true}),
      tool("forbidden"),
      tool("garbled"),
      tool("dropped"),
      tool("refund"),
      tool("gone")
    ]

    app = start_app(tools, [@new])
    wardrik = shop(context, app.url, @new)
    until_listed(wardrik)
    offered = read_offer(wardrik)
    Agent.update(app.state, &%{&1 | tools: List.delete(tools, tool("gone"))})

    assert_raise UnavailableError, fn -> offered["workers__busy"].run.(%{}, context()) end
    assert {:park, :in_doubt} = offered["workers__broken"].run.(%{}, context())
    assert {:park, :in_doubt} = offered["workers__dropped"].run.(%{}, context())

    assert {:error, "The tool worker's URL answered 403."} =
             offered["workers__forbidden"].run.(%{}, context())

    assert {:park, :in_doubt} = offered["workers__garbled"].run.(%{}, context())

    assert {:park, %Wardrik.Tool.Confirmation{}} = offered["workers__refund"].run.(%{}, context())

    assert {:error, "Unknown tool"} = offered["workers__gone"].run.(%{}, context())
    until_listed(wardrik)
    refute offers?(wardrik, "workers__gone")

    Agent.update(app.state, &%{&1 | tools: [tool("broken_read", %{"readOnlyHint" => true})]})
    :ok = Endpoint.list_again(wardrik.name)
    until_listed(wardrik)
    read = read_offer(wardrik)["workers__broken_read"]
    assert_raise LostError, fn -> read.run.(%{}, context()) end
  end

  test "counts a connection that is refused as a call that didn't run", context do
    app = start_app([@lookup], [@new])
    wardrik = shop(context, app.url, @new)
    until_listed(wardrik)
    %{"workers__lookup" => lookup} = read_offer(wardrik)

    reserve_port(app.url)
    stop_supervised!(:app)
    [endpoint] = Wardrik.Instance.fetch!(wardrik.name).workers

    _stopped =
      endpoint
      |> Endpoint.name()
      |> Module.concat(Finch)
      |> Finch.stop_pool(app.url)

    assert_raise UnavailableError, ~r/can't be reached/, fn ->
      lookup.run.(%{"order" => "A1"}, context())
    end

    :ok = Endpoint.list_again(wardrik.name)
    assert [%{problem: "connection refused", tools: ["lookup"]}] = until_listed(wardrik)
    assert offers?(wardrik, "workers__lookup")
  end

  test "waits on a person where the app asks to confirm, and sends the call again confirmed",
       context do
    app = start_app([tool("refund")], [@new])
    wardrik = shop(context, app.url, @new)
    until_listed(wardrik)
    events = Wardrik.events(wardrik)
    :ok = Wardrik.EventLog.subscribe(events, :all)
    scope = Wardrik.as(wardrik, maria())

    fake = Process.get(:fake)

    Wardrik.Testing.Model.answer(fake, [
      calling([call("call_1", "workers__refund", %{"order" => "A1"})]),
      answer("Refunded.")
    ])

    {:ok, agent} =
      Wardrik.Agent.define(scope, "acme/refunds",
        model: "anthropic:claude-haiku-4-5",
        tools: ["workers/*"],
        policy: Wardrik.Policy.new!(allow: ["workers/*"])
      )

    {:ok, _message} = Wardrik.Agent.ask(scope, agent, "Refund A1.")

    assert_receive {:request, %{"method" => "tools/call", "params" => %{"_meta" => first}}, _h}
    refute Map.has_key?(first, "confirmed")

    assert %{"data" => %{"interrupts" => [%{"id" => "call_1", "message" => "Refund A1?"}]}} =
             until("wardrik.run.interrupted")

    {:ok, _decided} = Wardrik.Agent.approve(scope, agent: agent, interrupt: "call_1")

    assert_receive {:request,
                    %{
                      "method" => "tools/call",
                      "params" => %{
                        "_meta" => %{"confirmed" => true, "idempotencyKey" => "call_1"}
                      }
                    }, _headers}

    assert %{"data" => %{"messages" => [_call, %{"role" => "tool"}, _answer]}} =
             until("wardrik.run.completed")
  end

  test "closes the call's connection when it stops waiting on the call", context do
    slow = put_in(tool("slow")["_meta"], %{"timeoutMs" => 300})
    app = start_app([slow], [@new])
    wardrik = shop(context, app.url, @new)
    until_listed(wardrik)
    %{"workers__slow" => tool} = read_offer(wardrik)

    assert {:park, :in_doubt} = tool.run.(%{}, context())
    assert_receive {:slow, first}

    endpoint = endpoint_pid(wardrik)
    assert :sys.get_state(endpoint).calls == %{}

    caller =
      spawn(fn -> tool.run.(%{}, context("call_2")) end)

    assert_receive {:slow, second}
    [%{pid: task}] = Map.values(:sys.get_state(endpoint).calls)
    ref = Process.monitor(task)
    Process.exit(caller, :kill)
    assert_receive {:DOWN, ^ref, :process, ^task, _reason}
    assert :sys.get_state(endpoint).calls == %{}
    for handler <- [first, second], do: send(handler, :release)
  end

  test "queues a call that finds every connection busy until one is free", context do
    app = start_app([tool("slow")], [@new])
    wardrik = shop(context, app.url, @new)
    until_listed(wardrik)
    %{"workers__slow" => tool} = read_offer(wardrik)
    test = self()

    for n <- 1..1_001 do
      spawn(fn -> send(test, {:ran, tool.run.(%{}, context("call_#{n}"))}) end)
    end

    handlers = for _n <- 1..1_000, do: assert_receive({:slow, _handler}, 10_000)
    refute_receive {:ran, _result}, 5_500
    for {:slow, handler} <- handlers, do: send(handler, :release)

    assert_receive {:slow, last}, 5_000
    send(last, :release)

    for _n <- 1..1_001, do: assert_receive({:ran, {:ok, _output, _usage}}, 10_000)
  end

  test "lists the tools again every five minutes and on list_again/1", context do
    app = start_app([@lookup], [@new])
    wardrik = shop(context, app.url, @new)
    until_listed(wardrik)

    endpoint = endpoint_pid(wardrik)
    left = Process.read_timer(:sys.get_state(endpoint).timer)
    assert left > :timer.minutes(4) and left <= :timer.minutes(5)

    Agent.update(app.state, &%{&1 | tools: [@lookup, tool("refund")]})
    send(endpoint, :list)
    until_listed(wardrik)
    assert offers?(wardrik, "workers__refund")

    Agent.update(app.state, &%{&1 | tools: [tool("refund")]})
    :ok = Endpoint.list_again(wardrik.name)
    until_listed(wardrik)
    refute offers?(wardrik, "workers__lookup")
  end

  test "restarts an endpoint that crashes once alone, and it offers its tools again", context do
    app = start_app([@lookup], [@new])
    wardrik = shop(context, app.url, @new)
    until_listed(wardrik)
    agent = Wardrik.Test.Wardrik.start_agent(wardrik, "acme/keeper")
    group = find_group(wardrik)

    kill_endpoint(wardrik)

    assert is_pid(endpoint_pid(wardrik))
    until_listed(wardrik)
    %{"workers__lookup" => lookup} = read_offer(wardrik)
    assert {:ok, _text, _context} = lookup.run.(%{"order" => "A1"}, context())
    assert Process.alive?(agent)
    assert find_group(wardrik) == group
  end

  test "starts an endpoint over after it crashes four times, and the agents keep running",
       context do
    app = start_app([@lookup], [@new])
    wardrik = shop(context, app.url, @new)
    until_listed(wardrik)
    agent = Wardrik.Test.Wardrik.start_agent(wardrik, "acme/keeper")
    group = find_group(wardrik)

    supervisor =
      wardrik.name
      |> Module.concat(Module.concat(WorkerEndpoint, :shop))
      |> Process.whereis()

    ref = Process.monitor(supervisor)
    for _crash <- 1..4, do: kill_endpoint(wardrik)
    assert_receive {:DOWN, ^ref, :process, ^supervisor, _reason}

    assert is_pid(endpoint_pid(wardrik))
    until_listed(wardrik)
    assert offers?(wardrik, "workers__lookup")
    assert Process.alive?(agent)
    assert find_group(wardrik) == group
  end

  defp find_group(wardrik) do
    wardrik
    |> Wardrik.Workers.group()
    |> Process.whereis()
  end

  test "lists the tools at a URL for a check, without an endpoint" do
    app = start_app([@lookup, tool("refund"), tool("busy")], [@new])

    assert {:ok, tools} = Endpoint.list_tools(app.url, [@new])
    assert Enum.map(tools, & &1["name"]) == ~w(lookup refund busy)
    assert {:error, "its URL answered 401."} = Endpoint.list_tools(app.url, [@old])
  end

  test "refuses a URL on plain http at a public host, unless http_hosts names it", context do
    error =
      assert_raise NimbleOptions.ValidationError, fn ->
        shop(context, "http://shop.example.com/wardrik/tools", @new)
      end

    assert Exception.message(error) =~ "add shop.example.com to http_hosts"
    assert {:error, _message} = Endpoint.check_url("ftp://shop.example.com/tools")
  end

  defp kill_endpoint(wardrik) do
    endpoint = endpoint_pid(wardrik)
    ref = Process.monitor(endpoint)
    Process.exit(endpoint, :kill)
    assert_receive {:DOWN, ^ref, :process, ^endpoint, :killed}
  end
end

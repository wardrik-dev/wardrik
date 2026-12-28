defmodule WardrikDaemon.HTTPWorkersTest.App do
  @moduledoc "An app that serves one tool at a URL, checks each signature, and tells the test."
  @behaviour Plug

  alias Wardrik.Triggers.Webhook

  @note %{
    "name" => "save_note",
    "description" => "Saves a note.",
    "inputSchema" => %{"type" => "object", "properties" => %{"text" => %{"type" => "string"}}},
    "annotations" => %{"readOnlyHint" => true}
  }

  @impl Plug
  def init(opts), do: opts

  @impl Plug
  def call(conn, %{test: test, secret: secret}) do
    {:ok, body, conn} = Plug.Conn.read_body(conn)
    request = %{body: body, headers: Map.new(conn.req_headers)}
    signed = Webhook.verify(request, verify: :standard, secret: secret, now: DateTime.utc_now())
    message = JSON.decode!(body)
    send(test, {:request, message})
    answer(conn, signed, message)
  end

  defp answer(conn, :ok, %{"method" => "tools/list", "id" => id}),
    do: json(conn, %{"jsonrpc" => "2.0", "id" => id, "result" => %{"tools" => [@note]}})

  defp answer(conn, :ok, %{"method" => "tools/call", "id" => id}) do
    result = %{"content" => [%{"type" => "text", "text" => "Saved."}]}
    json(conn, %{"jsonrpc" => "2.0", "id" => id, "result" => result})
  end

  defp answer(conn, {:error, _why}, _message), do: Plug.Conn.send_resp(conn, 401, "")

  defp json(conn, body) do
    conn
    |> Plug.Conn.put_resp_content_type("application/json")
    |> Plug.Conn.send_resp(200, JSON.encode!(body))
  end
end

defmodule WardrikDaemon.HTTPWorkersTest do
  use ExUnit.Case, async: true

  import WardrikDaemon.Test

  alias WardrikDaemon.Client
  alias WardrikDaemon.Config.Workers
  alias WardrikDaemon.HTTPWorkersTest.App
  alias WardrikDaemon.Tokens

  @secret "whsec_" <> Base.encode64("the shop's secret, 32 bytes long")

  defp start_app do
    server =
      start_supervised!(
        {Bandit, plug: {App, %{test: self(), secret: @secret}}, ip: :loopback, port: 0},
        id: :app
      )

    {:ok, {_ip, port}} = ThousandIsland.listener_info(server)
    "http://localhost:#{port}/wardrik/tools"
  end

  defp start(context, workers) do
    context = fake_model(dirs(context))
    port = free_port()

    write(context, "config.yaml", """
    org: growth
    http: {port: #{port}}
    web: {enabled: false}
    #{context.models}
    defaults: {model: #{model()}}
    workers:
    #{workers}
    """)

    context = start_daemon(context)
    Map.put(context, :url, "http://127.0.0.1:#{port}")
  end

  defp seal(context) do
    {:ok, _sealed} =
      Wardrik.run(context.admin, "secrets.put", %{
        "owner" => "deployment",
        "name" => "SHOP_WORKER_SECRET",
        "value" => @secret,
        "purpose" => "signing_secret"
      })

    :ok
  end

  defp until_listed(context) do
    [endpoint] = Wardrik.Instance.fetch!(context.wardrik).workers

    endpoint
    |> Wardrik.Workers.Endpoint.tasks()
    |> Task.Supervisor.children()
    |> Enum.each(&await_down/1)

    Wardrik.Workers.Endpoint.list(context.wardrik)
  end

  defp await_down(pid) do
    ref = Process.monitor(pid)
    assert_receive {:DOWN, ^ref, :process, ^pid, _reason}, 5_000
  end

  defp read_offer(context, agent) do
    %Wardrik.Context{agent_id: agent}
    |> Wardrik.Workers.tools(wardrik: context.wardrik)
    |> Enum.map(& &1.name)
  end

  defp calling(id, name, arguments) do
    message =
      ReqLLM.Context.assistant("",
        tool_calls: [ReqLLM.ToolCall.new(id, name, JSON.encode!(arguments))]
      )

    %ReqLLM.Response{id: "resp", model: "test", context: nil, message: message}
  end

  defp answer(text) do
    message = ReqLLM.Context.assistant(text)
    %ReqLLM.Response{id: "resp", model: "test", context: nil, message: message}
  end

  test "a worker at a URL serves the agents of its org's people, named as the app names them",
       context do
    url = start_app()
    context = start(context, "  shop: {url: #{url}, secret: SHOP_WORKER_SECRET}")
    jon = agent(context, "growth/@jon", "notes-jon", model: model(), tools: ["workers/*"])
    org = agent(context, "growth", "notes", model: model(), tools: ["workers/*"])

    seal(context)
    {:ok, %{"problems" => []}} = Wardrik.run(context.admin, "deployment.reload", %{})
    assert_receive {:request, %{"method" => "tools/list"}}, 5_000

    dirs = WardrikDaemon.Dirs.new(context.env)
    workers = config_workers(url)
    checks = WardrikDaemon.Doctor.Workers.check(workers, dirs, vault: &vault/1)

    assert [{:ok, "worker shop", "lists 1 tool at localhost:" <> found}] = checks
    assert found =~ "save_note"

    [%{tools: ["save_note"]}] = until_listed(context)
    assert read_offer(context, jon) == ["workers__save_note"]
    assert read_offer(context, org) == []

    Wardrik.Testing.Model.answer(context.fake, [
      calling("call_1", "workers__save_note", %{"text" => "Milk"}),
      answer("Saved.")
    ])

    {:ok, %{secret: secret}} =
      Tokens.create(context.daemon_store,
        name: "test",
        subject: "app:growth",
        expires: DateTime.add(DateTime.utc_now(), 1, :hour)
      )

    app = %Client{
      url: context.url,
      secret: secret,
      req_options: [headers: [{"wardrik-user", "jon"}]]
    }

    assert {:ok, _message} = Client.run(app, "agent.ask", %{"agent" => jon, "content" => "Milk"})
    assert_receive {:request, %{"method" => "tools/call", "params" => params}}, 5_000
    assert %{"principal" => "jon", "agent" => ^jon} = params["_meta"]
  end

  test "reads each worker's url, secrets and subject, the org's app unless set" do
    section = %{
      "shop" => %{"url" => "https://shop.example.com/tools", "secret" => "SHOP"},
      "desk" => %{
        "url" => "http://localhost:3000/tools",
        "secret" => ["DESK_NEW", "DESK_OLD"],
        "subject" => "user:growth/@ana"
      }
    }

    assert {:ok, workers} = Workers.read(section, "growth", [])

    assert Map.new(workers) == %{
             "shop" => [
               url: "https://shop.example.com/tools",
               secrets: ["SHOP"],
               subject: "app:growth"
             ],
             "desk" => [
               url: "http://localhost:3000/tools",
               secrets: ["DESK_NEW", "DESK_OLD"],
               subject: "user:growth/@ana"
             ]
           }

    for {worker, message} <- [
          {%{"url" => "http://shop.internal/tools", "secret" => "S"},
           "Use https, or add shop.internal to http_hosts"},
          {%{"url" => "https://shop.example.com"}, "required :secret option not found"},
          {%{"url" => "https://shop.example.com", "secret" => "S", "subject" => "agent:x"},
           "is app:ORG or user:ORG/@NAME"},
          {"https://shop.example.com", "is a worker's keys"}
        ] do
      assert {:error, "workers.shop" <> why} = Workers.read(%{"shop" => worker}, "growth", [])
      assert why =~ message
    end

    internal = %{"shop" => %{"url" => "http://shop.internal/tools", "secret" => "S"}}
    assert {:ok, [{"shop", shop}]} = Workers.read(internal, "growth", ["*.internal"])
    assert shop[:url] == "http://shop.internal/tools"
    assert {:ok, _workers} = Workers.read(internal, "growth", ["shop.internal"])
  end

  test "doctor says why it can't list a worker's tools", context do
    context = dirs(context)
    workers = config_workers("https://shop.example.com/tools")

    assert [{:fail, "worker shop", missing}] =
             WardrikDaemon.Doctor.Workers.check(workers, WardrikDaemon.Dirs.new(context.env),
               vault: fn _name -> :error end
             )

    assert missing =~ "wardrik vault put SHOP_WORKER_SECRET --for signing_secret"

    assert [{:warn, "worker shop", unchecked}] =
             WardrikDaemon.Doctor.Workers.check(workers, WardrikDaemon.Dirs.new(context.env), [])

    assert unchecked =~ "only the running daemon reads"
  end

  defp config_workers(url),
    do: [{"shop", [url: url, secrets: ["SHOP_WORKER_SECRET"], subject: "app:growth"]}]

  defp vault("SHOP_WORKER_SECRET"), do: {:ok, @secret}
end

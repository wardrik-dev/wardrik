defmodule WardrikDaemon.AppWorkersTest do
  use ExUnit.Case, async: true

  import WardrikDaemon.Test

  alias WardrikDaemon.Client
  alias WardrikDaemon.Test.Worker
  alias WardrikDaemon.Tokens

  @wait 5_000

  @note %{
    "name" => "save_note",
    "description" => "Saves a note.",
    "inputSchema" => %{"type" => "object", "properties" => %{"text" => %{"type" => "string"}}},
    "annotations" => %{"readOnlyHint" => true}
  }

  setup context do
    context = fake_model(dirs(context))
    port = free_port()

    write(context, "config.yaml", """
    org: payments
    orgs: {growth: {}, beta: {}}
    http: {port: #{port}}
    web: {enabled: false}
    #{context.models}
    defaults: {model: #{model()}}
    """)

    context = start_daemon(context)
    secret = token(context, "app:growth")

    Map.merge(context, %{
      url: "http://127.0.0.1:#{port}",
      sockets: "ws://127.0.0.1:#{port}/v1/workers",
      secret: secret
    })
  end

  defp token(context, subject) do
    {:ok, %{secret: secret}} =
      Tokens.create(context.daemon_store,
        name: "test",
        subject: subject,
        expires: DateTime.add(DateTime.utc_now(), 1, :hour)
      )

    secret
  end

  defp connect(context) do
    {:ok, worker} = Worker.start(context.sockets, context.secret, self())

    assert_receive {:worker, %{"method" => "initialize", "id" => id}}, @wait

    Worker.send_message(worker, %{
      "jsonrpc" => "2.0",
      "id" => id,
      "result" => %{"capabilities" => %{}}
    })

    assert_receive {:worker, %{"method" => "tools/list", "id" => list}}, @wait

    Worker.send_message(worker, %{
      "jsonrpc" => "2.0",
      "id" => list,
      "result" => %{"tools" => [@note]}
    })

    Worker.send_message(worker, %{"jsonrpc" => "2.0", "id" => "w1", "method" => "ping"})
    assert_receive {:worker, %{"id" => "w1", "result" => %{}}}, @wait

    worker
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

  defp answer(text),
    do: %ReqLLM.Response{
      id: "resp",
      model: "test",
      context: nil,
      message: ReqLLM.Context.assistant(text)
    }

  test "a person-less app token opens the workers' socket, and no other route", context do
    connect(context)
    app = %Client{url: context.url, secret: context.secret}

    for operation <- WardrikProtocol.operations(),
        operation.subject not in ["hook", "channel"] do
      input =
        for %{in: "path", name: name} <- operation.parameters,
            into: %{},
            do: {name, "x"}

      assert {:error, "unauthorized", message} = Client.run(app, operation.id, input),
             "#{operation.id} answered without a person"

      assert message =~ "Name them in Wardrik-User"
    end
  end

  test "an app's worker serves its own people's agents with no binding, and no one else's",
       context do
    definition = [model: model(), tools: ["workers/*"]]
    jon = agent(context, "growth/@jon", "notes-jon", definition)
    ana = agent(context, "growth/@ana", "notes-ana", definition)
    org = agent(context, "growth", "notes", definition)
    stranger = agent(context, "beta/@cy", "notes-cy", definition)

    connect(context)

    assert read_offer(context, jon) == ["workers__save_note"]
    assert read_offer(context, ana) == ["workers__save_note"]
    assert read_offer(context, org) == []
    assert read_offer(context, stranger) == []
  end

  test "an app's worker gets the person's ID as the app names them", context do
    jon = agent(context, "growth/@jon", "notes-jon", model: model(), tools: ["workers/*"])
    worker = connect(context)

    Wardrik.Testing.Model.answer(context.fake, [
      calling("call_1", "workers__save_note", %{"text" => "Milk"}),
      answer("Saved.")
    ])

    app = %Client{
      url: context.url,
      secret: context.secret,
      req_options: [headers: [{"wardrik-user", "jon"}]]
    }

    task =
      Task.async(fn -> Client.run(app, "agent.ask", %{"agent" => jon, "content" => "Milk"}) end)

    assert_receive {:worker, %{"method" => "tools/call", "id" => id, "params" => params}}, @wait
    assert %{"principal" => "jon", "agent" => ^jon} = params["_meta"]

    Worker.send_message(worker, %{
      "jsonrpc" => "2.0",
      "id" => id,
      "result" => %{"content" => [%{"type" => "text", "text" => "Saved."}]}
    })

    assert {:ok, _message} = Task.await(task, @wait)
  end

  test "names a person for an app's worker by their ID in the app, and for anyone else in full" do
    app = Wardrik.as(:none, %Wardrik.Principal{id: "app:growth"}, actor: {:app, "tok"})
    acting = Wardrik.as(:none, "growth/@jon", actor: {:app, "tok"})
    user = Wardrik.as(:none, "growth/@ana")

    for {scope, principal, named} <- [
          {app, "growth/@jon", "jon"},
          {acting, "growth/@jon", "jon"},
          {app, "payments/@ops", "payments/@ops"},
          {user, "growth/@jon", "growth/@jon"}
        ] do
      name = %Wardrik.HTTP.Authenticator.Name{scope: scope, principal: principal}
      assert WardrikDaemon.Authenticator.name_principal(name, nil) == named
    end
  end

  test "a user's worker gets the whole ID of the person a call acts for", context do
    jon = agent(context, "growth/@jon", "notes-jon", model: model(), tools: ["workers/*"])
    secret = token(context, "user:growth/@jon")
    worker = connect(%{context | secret: secret})

    Wardrik.Testing.Model.answer(context.fake, [
      calling("call_1", "workers__save_note", %{"text" => "Milk"}),
      answer("Saved.")
    ])

    me = %Client{url: context.url, secret: secret}

    task =
      Task.async(fn -> Client.run(me, "agent.ask", %{"agent" => jon, "content" => "Milk"}) end)

    assert_receive {:worker, %{"method" => "tools/call", "id" => id, "params" => params}}, @wait
    assert %{"principal" => "growth/@jon", "agent" => ^jon} = params["_meta"]

    Worker.send_message(worker, %{
      "jsonrpc" => "2.0",
      "id" => id,
      "result" => %{"content" => [%{"type" => "text", "text" => "Saved."}]}
    })

    assert {:ok, _message} = Task.await(task, @wait)
  end
end

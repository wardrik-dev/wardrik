defmodule WardrikDaemon.Test.EventReceiver do
  @moduledoc "Sends the test each request it gets, and answers with the next of `statuses`, then 204."
  @behaviour Plug

  @impl Plug
  def init(opts), do: opts

  @impl Plug
  def call(conn, test: test, statuses: statuses) do
    {:ok, body, conn} = Plug.Conn.read_body(conn)
    status = Agent.get_and_update(statuses, &next/1)
    send(test, {:request, status, body, Map.new(conn.req_headers)})
    Plug.Conn.send_resp(conn, status, "")
  end

  defp next([status | rest]), do: {status, rest}
  defp next([]), do: {204, []}
end

defmodule WardrikDaemon.EventWebhookTest do
  use ExUnit.Case, async: true

  import ExUnit.CaptureLog
  import WardrikDaemon.Test

  alias Wardrik.Notify.Webhook
  alias WardrikDaemon.EventWebhook
  alias WardrikDaemon.Test.EventReceiver

  @completed "wardrik.run.completed"

  setup :dirs

  defp receive_events(statuses \\ []) do
    port = free_port()
    statuses = start_supervised!({Agent, fn -> statuses end})

    start_supervised!(
      {Bandit,
       plug: {EventReceiver, test: self(), statuses: statuses},
       port: port,
       ip: {127, 0, 0, 1},
       startup_log: false}
    )

    "http://127.0.0.1:#{port}/events"
  end

  defp start_webhook(context, url) do
    opts = [name: :"webhook #{context.test}", url: url, secret: "s", types: [@completed]]
    start_supervised!({EventWebhook, opts})
    opts
  end

  defp send_event(opts, number, type \\ @completed) do
    event = %Wardrik.Event{id: "#{number}", type: type, data: %{}, time: DateTime.utc_now()}
    EventWebhook.handle_event(event, opts)
  end

  defp ids(body), do: for(%{"id" => id} <- JSON.decode!(body), do: id)

  test "posts the events config.yaml asks for, signed", context do
    context = fake_model(context)
    url = receive_events()

    write(context, "config.yaml", """
    org: acme
    http: {port: #{free_port()}}
    web: {enabled: false}
    #{context.models}
    defaults: {model: #{model()}}
    events: {url: "#{url}", secret: s3cret, types: [#{@completed}, wardrik.agent.defined]}
    """)

    context = start_daemon(context)
    id = agent(context, "acme", "triage")

    Wardrik.Testing.Model.answer(context.fake, [
      %ReqLLM.Response{
        id: "resp",
        model: "test",
        context: nil,
        message: ReqLLM.Context.assistant("Done.")
      }
    ])

    assert {:ok, _reply} = Wardrik.Agent.reply(context.admin, id, "Go.")

    assert_receive {:request, 204, body, headers}, 5_000
    assert headers["content-type"] == "application/cloudevents-batch+json"
    assert headers["x-wardrik-signature"] == Webhook.sign("s3cret", body)

    events = JSON.decode!(body)
    assert Enum.map(events, & &1["type"]) == ["wardrik.agent.defined", @completed]
    assert %{"specversion" => "1.0", "agent" => ^id, "sequence" => _padded} = List.last(events)
  end

  test "posts 100 events at a time, in order, and only the types it's given", context do
    url = receive_events()
    opts = start_webhook(context, url)

    send_event(opts, 0, "wardrik.run.started")
    for number <- 1..150, do: send_event(opts, number)

    assert_receive {:request, 204, first, _headers}, 5_000
    assert_receive {:request, 204, second, _headers}, 5_000
    assert ids(first) == Enum.map(1..100, &to_string/1)
    assert ids(second) == Enum.map(101..150, &to_string/1)
    refute_received {:request, _status, _body, _headers}
  end

  test "posts the same events again after a failure, before later ones", context do
    log =
      capture_log(fn ->
        url = receive_events([503])
        opts = start_webhook(context, url)
        send_event(opts, 1)

        assert_receive {:request, 503, failed, _headers}, 5_000
        send_event(opts, 2)
        assert_receive {:request, 204, ^failed, _headers}, 5_000
        assert_receive {:request, 204, later, _headers}, 5_000
        assert ids(later) == ["2"]
      end)

    assert log =~ "it answered 503. Trying again."
  end

  test "drops the oldest events once 10,000 wait, and logs how many", context do
    log =
      capture_log(fn ->
        url = receive_events()
        opts = start_webhook(context, url)
        for number <- 1..10_003, do: send_event(opts, number)
        assert_receive {:request, 204, body, _headers}, 5_000
        assert ["4" | _later] = ids(body)
      end)

    assert log =~ "Dropped 3 events, because more than 10000 were waiting."
  end

  test "signs each request with the deployment's secret as it is then, and waits for one",
       context do
    secrets = start_supervised!(Supervisor.child_spec({Agent, fn -> %{} end}, id: :secrets))
    test = self()

    vault = fn name ->
      read = Agent.get(secrets, &Map.fetch(&1, name))
      send(test, {:read, read})
      read
    end

    url = receive_events()
    opts = [name: :"webhook #{context.test}", url: url, vault: vault, types: [@completed]]
    start_supervised!({EventWebhook, opts})

    log =
      capture_log(fn ->
        send_event(opts, 1)
        assert_receive {:read, :error}, 5_000
        Agent.update(secrets, &Map.put(&1, "EVENTS_SECRET", "first"))
        assert_receive {:request, 204, body, headers}, 5_000
        assert headers["x-wardrik-signature"] == Webhook.sign("first", body)
        refute_received {:request, _status, _body, _headers}
      end)

    assert log =~ "the deployment holds no secret EVENTS_SECRET to sign them with. Trying again."

    Agent.update(secrets, &Map.put(&1, "EVENTS_SECRET", "second"))
    send_event(opts, 2)
    assert_receive {:request, 204, body, headers}, 5_000
    assert headers["x-wardrik-signature"] == Webhook.sign("second", body)
  end

  test "posts later events after posting crashes", context do
    url = receive_events()
    opts = start_webhook(context, url)
    poster = Module.concat(opts[:name], "Poster")
    tasks = Module.concat(opts[:name], "Tasks")
    ref = Process.monitor(tasks)
    _state = :sys.get_state(tasks)

    poster
    |> GenServer.whereis()
    |> Process.exit(:kill)

    assert_receive {:DOWN, ^ref, :process, _tasks, :shutdown}
    assert %{active: 2} = Supervisor.count_children(opts[:name])

    send_event(opts, 1)
    assert_receive {:request, 204, body, _headers}, 5_000
    assert ids(body) == ["1"]
  end
end

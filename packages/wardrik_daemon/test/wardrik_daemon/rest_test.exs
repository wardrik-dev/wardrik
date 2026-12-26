defmodule WardrikDaemon.RestTest do
  use ExUnit.Case, async: true

  import ExUnit.CaptureLog

  alias WardrikDaemon.AgentRecords
  alias WardrikDaemon.Config

  @document %{
    "kind" => "discovery#restDescription",
    "name" => "notes",
    "auth" => %{"oauth2" => %{}},
    "resources" => %{
      "notes" => %{
        "methods" => %{
          "list" => %{
            "id" => "notes.notes.list",
            "httpMethod" => "GET",
            "path" => "v1/notes",
            "scopes" => ["notes"]
          }
        }
      }
    }
  }

  setup context do
    store = Wardrik.Store.ETS.new(name: :"store #{context.test}")
    start_supervised!({Wardrik.Store, store})
    store = Wardrik.Store.scope(store, "wardrik_daemon")
    wardrik = Module.concat(__MODULE__, "W#{System.unique_integer([:positive])}")

    dir =
      Path.join(System.tmp_dir!(), "rest_#{System.pid()}_#{System.unique_integer([:positive])}")

    File.mkdir_p!(dir)
    notes = Path.join(dir, "notes.json")
    File.write!(notes, JSON.encode!(@document))
    on_exit(fn -> File.rm_rf!(dir) end)
    %{store: store, wardrik: wardrik, dir: dir}
  end

  defp entry(discovery) do
    %Config.Rest{
      reader: :discovery,
      location: discovery,
      options: [base_url: "https://notes.test/", auth: %{"oauth2" => {:credential, "notes"}}]
    }
  end

  defp start(context, apis, opts \\ []) do
    config = %Config{
      org: "platform",
      orgs: %{
        "growth" => %{
          mcp: [],
          harnesses: [],
          rest: ["notes"],
          channels: [],
          notify: [],
          policy: nil
        }
      },
      rest: apis
    }

    start_supervised!(
      {WardrikDaemon.Rest,
       [
         name: WardrikDaemon.Rest.name(context.wardrik),
         apis: apis,
         dir: context.dir,
         egress: &WardrikRest.API.https/1
       ] ++ opts}
    )

    WardrikDaemon.Rest.capabilities(context.wardrik, context.store, config)
  end

  defp offer(context, capabilities, owner) do
    {:ok, record} =
      AgentRecords.create(context.store,
        owner: owner,
        name: "analyst#{System.unique_integer([:positive])}",
        source: :api
      )

    agent = Wardrik.Context.new(agent_id: record.id)
    for {_name, {module, opts}} <- capabilities, tool <- module.tools(agent, opts), do: tool.name
  end

  test "names a tool group after each API, for the orgs that use it", context do
    capabilities = start(context, [{"notes", entry("notes.json")}])

    assert [{"notes", _capability}] = capabilities
    assert offer(context, capabilities, "growth") == ["notes__notes_list"]
    assert offer(context, capabilities, "platform") == []
  end

  test "reads an OpenAPI document in YAML, with a scheme it doesn't name", context do
    notes = Path.join(context.dir, "notes.yaml")

    File.write!(notes, """
    openapi: 3.1.0
    info: {title: Notes}
    paths:
      /notes:
        get: {operationId: notes.list}
    """)

    entry = %Config.Rest{
      reader: :openapi,
      location: "notes.yaml",
      options: [
        base_url: "https://notes.test/v1",
        schemes: %{"token" => :bearer},
        auth: %{"token" => {:credential, "notes"}}
      ]
    }

    capabilities = start(context, [{"notes", entry}])
    assert offer(context, capabilities, "growth") == ["notes__notes_list"]
  end

  test "fetches a description from its URL", context do
    Req.Test.stub(context.test, &Req.Test.json(&1, @document))

    capabilities =
      start(context, [{"notes", entry("https://notes.test/$discovery/rest")}],
        req_options: [plug: {Req.Test, context.test}]
      )

    assert offer(context, capabilities, "growth") == ["notes__notes_list"]
  end

  test "offers no tools while a description doesn't read, and says why", context do
    log =
      capture_log(fn ->
        capabilities =
          start(context, [
            {"notes", entry("missing.json")},
            {"plain", entry("http://notes.test/rest")}
          ])

        assert offer(context, capabilities, "growth") == []

        :ok =
          context.wardrik
          |> WardrikDaemon.Rest.name()
          |> GenServer.call(:await_read)
      end)

    assert log =~
             "rest.notes isn't read: #{context.dir}/missing.json doesn't read: no such file or directory."

    assert log =~ "rest.plain isn't read: http://notes.test/rest isn't an https URL."
  end

  test "doesn't hold up an agent while it reads a description again", context do
    test = self()

    Req.Test.stub(context.test, fn conn ->
      send(test, {:reading, self()})
      receive do: (:answer -> Req.Test.json(conn, @document))
    end)

    {capabilities, _log} =
      with_log(fn ->
        start(
          context,
          [{"notes", entry("missing.json")}],
          req_options: [plug: {Req.Test, context.test}]
        )
      end)

    assert offer(context, capabilities, "growth") == []

    rest = WardrikDaemon.Rest.name(context.wardrik)
    send(rest, {:read, [{"notes", entry("https://notes.test/$discovery/rest")}]})
    assert_receive {:reading, reader}
    assert offer(context, capabilities, "growth") == []

    send(reader, :answer)
    :ok = GenServer.call(rest, :await_read)
    assert offer(context, capabilities, "growth") == ["notes__notes_list"]
  end

  test "reads a description again until it does", context do
    {capabilities, _log} = with_log(fn -> start(context, [{"notes", entry("later.json")}]) end)

    assert offer(context, capabilities, "growth") == []

    later = Path.join(context.dir, "later.json")
    File.write!(later, JSON.encode!(@document))
    rest = WardrikDaemon.Rest.name(context.wardrik)
    send(rest, {:read, [{"notes", entry("later.json")}]})
    :ok = GenServer.call(rest, :await_read)

    assert offer(context, capabilities, "growth") == ["notes__notes_list"]
  end

  describe "a saved API" do
    setup context do
      test = self()

      Req.Test.stub(context.test, fn conn ->
        send(test, :described)
        Req.Test.json(conn, @document)
      end)

      start(context, [], req_options: [plug: {Req.Test, context.test}], largest: 5_120)
      %{rest: WardrikDaemon.Rest.name(context.wardrik)}
    end

    test "is read once, and shared", %{rest: rest} do
      saved = {"notes", entry("https://notes.test/$discovery/rest")}
      assert WardrikDaemon.Rest.read_saved(rest, saved) == :ok
      assert_received :described

      assert {:ok, %WardrikRest.API{name: "notes"}} = WardrikDaemon.Rest.fetch_saved(rest, saved)
      refute_received :described

      assert WardrikDaemon.Rest.forget_saved(rest, saved) == :ok
      assert {:ok, %WardrikRest.API{}} = WardrikDaemon.Rest.fetch_saved(rest, saved)
      assert_received :described
    end

    test "is never read from a file, nor kept when it's too large", context do
      rest = context.rest

      assert {:error, message} =
               WardrikDaemon.Rest.read_saved(rest, {"notes", entry("notes.json")})

      assert message =~ "notes.json isn't an https URL"
      refute_received :described

      large =
        Map.update!(@document, "resources", fn resources ->
          Map.new(1..40, &{"notes#{&1}", resources["notes"]})
        end)

      Req.Test.stub(context.test, &Req.Test.json(&1, large))
      saved = {"notes", entry("https://notes.test/$discovery/rest")}

      assert {:error, message} = WardrikDaemon.Rest.read_saved(rest, saved)
      assert message =~ ~r/^notes takes [\d.]+ KB, more than the 5.0 KB allowed\./
    end

    test "waits a minute before it reads a description that failed again", context do
      rest = context.rest
      test = self()

      Req.Test.stub(context.test, fn conn ->
        send(test, :described)
        Plug.Conn.send_resp(conn, 500, "")
      end)

      saved = {"notes", entry("https://notes.test/$discovery/rest")}

      {result, log} = with_log(fn -> WardrikDaemon.Rest.fetch_saved(rest, saved) end)
      assert {:error, _reason} = result
      assert log =~ "The saved API notes isn't read"
      assert_received :described

      assert {:error, _reason} = WardrikDaemon.Rest.fetch_saved(rest, saved)
      refute_received :described

      {_result, _log} = with_log(fn -> WardrikDaemon.Rest.read_saved(rest, saved) end)
      assert_received :described
    end
  end
end

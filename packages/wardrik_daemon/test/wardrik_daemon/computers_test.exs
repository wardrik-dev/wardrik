defmodule WardrikDaemon.ComputersTest do
  use ExUnit.Case, async: true

  alias WardrikDaemon.AgentRecords
  alias WardrikDaemon.Computers
  alias WardrikDaemon.Config

  setup context do
    store = Wardrik.Store.ETS.new(name: :"store #{context.test}")
    start_supervised!({Wardrik.Store, store})
    %{store: Wardrik.Store.scope(store, "wardrik_daemon")}
  end

  test "offers each computer's tools by its name, to the orgs that use it", context do
    wardrik = Module.concat(__MODULE__, Offered)
    Req.Test.stub(__MODULE__, &Req.Test.json(&1, %{sprites: [], has_more: false}))

    config = %Config{
      org: "platform",
      orgs: %{"payments" => entry(["app"])},
      computers: %Config.Computers{
        adapter:
          {WardrikComputer.Sprites, token: "t0k", req_options: [plug: {Req.Test, __MODULE__}]},
        templates: [{"app", [image: "node:24"]}, {"api", [image: "node:24"]}]
      }
    }

    child = Computers.child(wardrik, config, vault: fn _name -> :error end)
    start_supervised!(child)
    capabilities = Computers.capabilities(wardrik, context.store, config)
    assert Enum.map(capabilities, &elem(&1, 0)) == ["app", "api"]

    assert list_tools(context, capabilities, "payments") ==
             ~w(app__run app__write app__view app__serve app__delete)

    assert "api__run" in list_tools(context, capabilities, "platform")
    assert list_tools(context, capabilities, "growth") == []
  end

  test "runs computers without any in config.yaml, with the deployment's token" do
    test = self()

    Req.Test.stub(__MODULE__, fn conn ->
      send(test, {:asked, Plug.Conn.get_req_header(conn, "authorization")})
      Req.Test.json(conn, %{sprites: [], has_more: false})
    end)

    sprites = [req_options: [plug: {Req.Test, __MODULE__}]]
    computers = %Config.Computers{adapter: {WardrikComputer.Sprites, sprites}, templates: []}
    vault = fn "SPRITES_TOKEN" -> {:ok, "saved"} end
    config = %Config{computers: computers}

    {WardrikComputer, opts} = Computers.child(__MODULE__, config, vault: vault)
    opts = Keyword.put(opts, :sweep, :infinity)
    start_supervised!({WardrikComputer, opts})

    assert WardrikComputer.sweep(opts[:name]) == {:ok, []}
    assert_received {:asked, ["Bearer saved"]}
  end

  test "gives computers on Kubernetes only their own options" do
    kubernetes = [namespace: "computers"]

    computers = %Config.Computers{
      adapter: {WardrikComputer.Kubernetes, kubernetes},
      templates: []
    }

    vault = fn _name -> {:error, :not_found} end

    {WardrikComputer, opts} =
      Computers.child(__MODULE__, %Config{computers: computers}, vault: vault)

    assert opts[:adapter] == {WardrikComputer.Kubernetes, kubernetes}
  end

  test "shares files with the deployment's media token" do
    config = %Config{
      computers: %Config.Computers{
        adapter: {WardrikComputer.Sprites, []},
        templates: [],
        storage: {WardrikComputer.MediaService, url: "https://m.test"}
      }
    }

    vault = fn "MEDIA_TOKEN" -> {:ok, "saved"} end
    {WardrikComputer, opts} = Computers.child(__MODULE__, config, vault: vault)
    {storage, media} = opts[:storage]

    plug = fn conn ->
      assert Plug.Conn.get_req_header(conn, "authorization") == ["Bearer saved"]
      Req.Test.json(conn, %{})
    end

    assert storage.check([req_options: [plug: plug]] ++ media) == {:ok, "answers"}
  end

  defp list_tools(context, capabilities, owner) do
    {:ok, record} =
      AgentRecords.create(context.store, owner: owner, name: "builder", source: :api)

    agent = Wardrik.Context.new(agent_id: record.id)
    for {_name, {module, opts}} <- capabilities, tool <- module.tools(agent, opts), do: tool.name
  end

  defp entry(computers),
    do: %{
      mcp: [],
      harnesses: [],
      rest: [],
      computers: computers,
      channels: [],
      notify: [],
      policy: nil
    }
end

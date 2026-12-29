defmodule WardrikDaemon.DirectTest do
  use ExUnit.Case, async: true

  import ExUnit.CaptureLog
  import WardrikDaemon.Test

  alias Wardrik.Chat.Agents.Request
  alias WardrikDaemon.AgentRecords
  alias WardrikDaemon.Config
  alias WardrikDaemon.Direct

  setup context do
    store = Wardrik.Store.ETS.new(name: :"store #{context.test}")
    start_supervised!({Wardrik.Store, store})

    context
    |> dirs()
    |> Map.put(:store, Wardrik.Store.scope(store, "wardrik_daemon"))
  end

  defp read_config_with(context, text) do
    write(context, "config.yaml", text)

    context.env
    |> WardrikDaemon.Dirs.new()
    |> Config.read(context.env)
  end

  defp build_request,
    do: %Request{
      channel: "slack",
      workspace: "T1",
      room: "D1",
      direct?: true,
      principal: %Wardrik.Principal{id: "acme/@ana"}
    }

  test "answers a channel's direct messages with the agent it names, in the org it serves",
       context do
    assert {:ok, config} =
             read_config_with(context, """
             org: acme
             orgs: {growth: {channels: [team]}}
             channels:
               slack: {type: slack, token: x, direct: assistant}
               team: {type: slack, token: x, direct: assistant}
               quiet: {type: slack, token: x}
             """)

    {:ok, acme} =
      AgentRecords.create(context.store, owner: "acme", name: "assistant", source: :file)

    {:ok, growth} =
      AgentRecords.create(context.store, owner: "growth", name: "assistant", source: :file)

    channels =
      config.channels
      |> Direct.place(%{wardrik: :w, store: context.store}, config.org)
      |> Map.new()

    assert {WardrikSlack, quiet} = channels["quiet"]
    refute Keyword.has_key?(quiet, :agents)

    agent = fn name ->
      {WardrikSlack, opts} = channels[name]
      {module, direct} = Keyword.fetch!(opts, :agents)
      module.find_agent(build_request(), direct)
    end

    assert agent.("slack") == {:ok, acme.id}
    assert agent.("team") == {:ok, growth.id}

    {WardrikSlack, opts} = channels["slack"]
    {module, direct} = Keyword.fetch!(opts, :agents)

    assert module.find_agent(%{build_request() | room: "C1", direct?: false}, direct) ==
             :default
  end

  test "says when the agent it names isn't there", context do
    opts = [name: "assistant", store: context.store, org: "acme"]

    assert Direct.find_agent(build_request(), opts) ==
             {:error, "There's no agent assistant to answer direct messages."}
  end

  test "makes each member an agent of their own from the one direct names, once", context do
    write(context, "config.yaml", """
    org: acme
    http: {port: #{free_port()}}
    web: {enabled: false}
    defaults: {model: #{model()}}
    channels: {slack: {type: slack, token: x, signing_secret: x}}
    """)

    write(context, "agents/assistant.md", """
    ---
    description: Helps.
    channels: [slack]
    triggers: [{name: daily, every: 1d, prompt: Look around.}]
    ---
    You help.
    """)

    context = start_daemon(context)
    opts = [name: "assistant", store: context.daemon_store, wardrik: context.wardrik, org: "acme"]

    assert {:ok, id} = Direct.Members.find_agent(build_request(), opts)
    assert {:ok, ^id} = Direct.Members.find_agent(build_request(), opts)

    assert {:ok, %{owner: "acme/@ana", name: "assistant.ana"}} =
             AgentRecords.fetch(context.daemon_store, id)

    assert {:ok, %{"definition" => definition}} =
             Wardrik.run(context.admin, "agent.definition", %{"agent" => id})

    assert %{"description" => "Helps.", "channels" => ["slack"]} = definition
    refute Map.has_key?(definition, "triggers")

    {:ok, assistant} = AgentRecords.fetch_by_name(context.daemon_store, "acme", "assistant")

    assert {:ok, %{"definition" => %{"triggers" => [_daily]}}} =
             Wardrik.run(context.admin, "agent.definition", %{"agent" => assistant.id})

    admin = %{build_request() | principal: %Wardrik.Principal{id: "admin"}}
    assert Direct.Members.find_agent(admin, opts) == {:ok, assistant.id}
  end

  test "defines members' agents again when the agent they're made from is", context do
    write(context, "config.yaml", """
    org: acme
    http: {port: #{free_port()}}
    web: {enabled: false}
    defaults: {model: #{model()}}
    channels: {slack: {type: slack, token: x, signing_secret: x}}
    """)

    write(context, "agents/assistant.md", "---\nchannels: [slack]\n---\nYou help.\n")

    context = start_daemon(context)
    opts = [name: "assistant", store: context.daemon_store, wardrik: context.wardrik, org: "acme"]
    ben = %{build_request() | principal: %Wardrik.Principal{id: "acme/@ben"}}

    assert {:ok, ana} = Direct.Members.find_agent(build_request(), opts)
    assert {:ok, ben} = Direct.Members.find_agent(ben, opts)
    assert {:ok, nil} = Wardrik.run(context.admin, "agent.forget", %{"agent" => ben})

    reminder = %{"agent" => ana, "trigger" => "oven", "every" => "1h", "prompt" => "Check it."}
    assert {:ok, _trigger} = Wardrik.run(context.admin, "agent.trigger_set", reminder)

    write(context, "agents/assistant.md", """
    ---
    channels: [slack]
    triggers: [{name: daily, every: 1d, prompt: Look around.}]
    ---
    You help, briefly.
    """)

    capture_log(fn -> assert {:ok, _nodes} = Wardrik.Deployment.reload(context.admin) end)

    assert {:ok, %{"definition" => definition}} =
             Wardrik.run(context.admin, "agent.definition", %{"agent" => ana})

    assert definition["instructions"] =~ "briefly"
    assert [%{"name" => "oven", "prompt" => "Check it."}] = definition["triggers"]

    assert {:error, %Wardrik.Error{type: :not_found}} =
             Wardrik.run(context.admin, "agent.definition", %{"agent" => ben})
  end

  test "reads an agent per member from config.yaml", context do
    assert {:ok, config} =
             read_config_with(
               context,
               "channels: {slack: {type: slack, token: x, direct: {agent: assistant, per: member}}}"
             )

    assert {WardrikSlack, opts} = Map.new(config.channels)["slack"]
    assert opts[:agents] == {Direct.Members, name: "assistant"}

    assert {:error, why} =
             read_config_with(
               context,
               "channels: {slack: {type: slack, token: x, direct: {agent: assistant, per: room}}}"
             )

    assert why =~ "per: member"
  end

  test "refuses a name no agent could have", context do
    assert {:error, why} =
             read_config_with(
               context,
               "channels: {slack: {type: slack, token: x, direct: \"a b\"}}"
             )

    assert why =~ "channels.slack"
    assert why =~ "is an agent's name"
  end
end

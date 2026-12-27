defmodule WardrikDaemon.AssistantTest do
  use ExUnit.Case, async: true

  import WardrikDaemon.Test

  alias WardrikDaemon.AgentRecords

  setup context do
    context = fake_model(dirs(context))

    write(context, "config.yaml", """
    org: acme
    orgs: {growth: {}}
    http: {port: #{free_port()}}
    web: {enabled: false}
    #{context.models}
    defaults: {model: #{model()}}
    roles:
      workers: {rules: [{verbs: [create, define, trigger_set, trigger_remove, instructions_set, context_set,
            notify_set, describe, read, ask], kinds: [agent]}]}
    bindings:
      - {org: acme, role: workers, subjects: [agent:assistant, agent:aide, user:acme/@bo]}
    """)

    write(context, "policies/makes.yaml", "allow: [agent_create, org_agent_create]\n")

    aide = """
    description: The assistant.
    tools: [agents/*, agent_create, org_agent_create]
    policy: makes
    ---
    You make workers.
    """

    write(context, "agents/assistant.md", "---\n" <> aide)
    write(context, "agents/aide.md", "---\norg: growth\n" <> aide)

    start_daemon(context)
  end

  defp answers(context, responses), do: Wardrik.Testing.Model.answer(context.fake, responses)

  defp calling(name, args) do
    message =
      ReqLLM.Context.assistant("",
        tool_calls: [ReqLLM.ToolCall.new("call_1", name, JSON.encode!(args))]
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

  defp create(context, aide, args) do
    answers(context, [calling("agent_create", args), answer("Done.")])
    {:ok, _reply} = Wardrik.Agent.reply(context.admin, aide, "Watch our rivals.")
    {:ok, timeline} = Wardrik.run(context.admin, "agent.timeline", %{"agent" => aide})
    timeline
  end

  @worker %{
    "name" => "rivals-watch",
    "definition" => %{
      "description" => "rivals-watch: watches rivals.",
      "instructions" => "Watch our rivals."
    }
  }

  test "the assistant makes a worker of its own org, by name", context do
    aide = id(context, "acme", "assistant")
    create(context, aide, @worker)

    assert {:ok, record} =
             AgentRecords.fetch_by_name(context.daemon_store, "acme", "rivals-watch")

    assert %{org: "acme", owner: "acme"} = record

    assert {:ok, %Wardrik.Definition{description: "rivals-watch: watches rivals."}, _problems} =
             Wardrik.Agent.definition(context.admin, record.id)

    # It's held to its maker's policy, and agents_list describes it.
    agents_list = calling("agents_list", %{})
    answers(context, [agents_list, answer("Listed.")])
    {:ok, _reply} = Wardrik.Agent.reply(context.admin, aide, "What runs?")

    {:ok, %{"events" => events}} =
      Wardrik.run(context.admin, "agent.events", %{"agent" => aide})

    assert Enum.any?(events, &(inspect(&1) =~ "rivals-watch: watches rivals."))

    # The name is the org's, so a second worker of the name is refused.
    create(context, aide, @worker)

    assert [_one] =
             for(
               r <- AgentRecords.in_org(context.daemon_store, "acme"),
               r.name == "rivals-watch",
               do: r
             )
  end

  test "forgetting a worker removes its record, so nothing of it is left", context do
    aide = id(context, "acme", "assistant")
    create(context, aide, @worker)
    worker = id(context, "acme", "rivals-watch")

    {:ok, nil} = Wardrik.run(context.admin, "agent.forget", %{"agent" => worker})

    assert AgentRecords.fetch(context.daemon_store, worker) == :error
    assert AgentRecords.fetch_by_name(context.daemon_store, "acme", "rivals-watch") == :error
  end

  # acme's binding names an aide, but growth's aide is no agent of acme.
  test "an assistant can't make a worker in an org it isn't bound in", context do
    aide = id(context, "growth", "aide")
    assert inspect(create(context, aide, @worker)) =~ "You may not make agents for growth."

    assert AgentRecords.fetch_by_name(context.daemon_store, "growth", "rivals-watch") == :error
    assert AgentRecords.fetch_by_name(context.daemon_store, "acme", "rivals-watch") == :error

    # Nor can acme's put one elsewhere: its name can't name an org, and its owner is its own.
    acme = id(context, "acme", "assistant")

    assert inspect(create(context, acme, %{@worker | "name" => "growth/rivals-watch"})) =~
             "name"

    assert AgentRecords.fetch_by_name(context.daemon_store, "growth", "rivals-watch") == :error
    records = AgentRecords.in_org(context.daemon_store, "growth")
    assert Enum.map(records, & &1.name) == ["aide"]
  end

  defp make_own(context, person) do
    daemon = %{wardrik: context.wardrik, store: context.daemon_store}
    input = %{"name" => "assistant." <> person, "from" => id(context, "acme", "assistant")}

    {:ok, record} =
      WardrikDaemon.CreateAgent.create(daemon, context.admin, {"acme/@" <> person, input})

    record
  end

  test "a person's own assistant makes workers that are the person's", context do
    own = make_own(context, "ana")
    assert %{org: "acme", owner: "acme/@ana", name: "assistant.ana"} = own

    assert {:ok, %Wardrik.Definition{description: "The assistant.", policy: "makes"}, _problems} =
             Wardrik.Agent.definition(context.admin, own.id)

    create(context, own.id, @worker)

    assert {:ok, %{owner: "acme/@ana"}} =
             AgentRecords.fetch_by_name(context.daemon_store, "acme", "rivals-watch")
  end

  test "a worker for the whole org takes org_agent_create", context do
    aide = id(context, "acme", "assistant")
    answers(context, [calling("org_agent_create", @worker), answer("Done.")])
    {:ok, _reply} = Wardrik.Agent.reply(context.admin, aide, "Watch our rivals, for the team.")

    assert {:ok, %{owner: "acme"}} =
             AgentRecords.fetch_by_name(context.daemon_store, "acme", "rivals-watch")
  end

  test "a person's assistant can't make the org's workers unless the person may", context do
    own = make_own(context, "ana")
    answers(context, [calling("org_agent_create", @worker), answer("Done.")])
    {:ok, _reply} = Wardrik.Agent.reply(context.admin, own.id, "Watch our rivals, for the team.")
    {:ok, timeline} = Wardrik.run(context.admin, "agent.timeline", %{"agent" => own.id})

    assert inspect(timeline) =~ "You may not make agents for acme."
    assert AgentRecords.fetch_by_name(context.daemon_store, "acme", "rivals-watch") == :error
  end

  test "a person's assistant makes the org's workers for a person who may", context do
    own = make_own(context, "bo")
    answers(context, [calling("org_agent_create", @worker), answer("Done.")])
    {:ok, _reply} = Wardrik.Agent.reply(context.admin, own.id, "Watch our rivals, for the team.")

    assert {:ok, %{owner: "acme"}} =
             AgentRecords.fetch_by_name(context.daemon_store, "acme", "rivals-watch")
  end

  test "an agent made from another takes its definition without triggers", context do
    write(context, "agents/brief.md", """
    ---
    description: Briefs.
    triggers: [{name: daily, every: 1d, prompt: Brief.}]
    ---
    You brief.
    """)

    {:ok, _nodes} = Wardrik.Deployment.reload(context.admin)
    daemon = %{wardrik: context.wardrik, store: context.daemon_store}

    input = %{
      "name" => "brief.ana",
      "from" => id(context, "acme", "brief"),
      "description" => "Ana's."
    }

    {:ok, copy} = WardrikDaemon.CreateAgent.create(daemon, context.admin, {"acme/@ana", input})

    assert {:ok, %Wardrik.Definition{description: "Ana's.", triggers: nil}, _problems} =
             Wardrik.Agent.definition(context.admin, copy.id)

    other = %{"name" => "brief.bo", "from" => id(context, "growth", "aide")}

    assert {:error, %Wardrik.Error{message: "Make it from an agent of acme."}} =
             WardrikDaemon.CreateAgent.create(daemon, context.admin, {"acme/@bo", other})
  end
end

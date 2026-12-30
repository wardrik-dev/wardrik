defmodule Wardrik.Operations.ConversationsTest do
  use ExUnit.Case, async: true

  import Wardrik.Test.LLM
  import Wardrik.Test.Wardrik

  alias Wardrik.Operations.Conversations
  alias Wardrik.Operations.Conversations.Access
  alias Wardrik.Operations.Conversations.Recorder
  alias Wardrik.Principal
  alias Wardrik.Testing.Model

  setup :start_wardrik

  setup %{wardrik: wardrik} do
    event_log = Wardrik.events(wardrik)
    :ok = Wardrik.EventLog.subscribe(event_log, :all)
    %{scope: owner(wardrik)}
  end

  defp define(scope),
    do:
      run!(scope, "agent.define", %{
        "agent" => "acme/triage",
        "model" => "anthropic:claude-haiku-4-5"
      })

  defp ask(scope, nil, text), do: send_message(scope, %{"content" => text})

  defp ask(scope, conversation, text),
    do: send_message(scope, %{"conversation" => conversation, "content" => text})

  defp send_message(scope, input) do
    run!(scope, "agent.ask", Map.put(input, "agent", "acme/triage"))
    until("wardrik.run.completed")
  end

  defp record(wardrik) do
    wardrik.name
    |> Recorder.name()
    |> :sys.get_state()
  end

  defp list(scope, input) do
    scope
    |> run!("conversations.list", input)
    |> Map.fetch!("conversations")
  end

  test "titles a conversation by its first message, and lists it by its latest", %{
    fake: fake,
    wardrik: wardrik,
    scope: scope
  } do
    Model.answer(fake, for(_n <- 1..4, do: answer("Done.")))
    define(scope)
    slack = Wardrik.as(wardrik, maria(), actor: {:channel, "slack"})

    ask(scope, nil, "The main conversation isn't listed")
    ask(slack, "conv_a", "  Plan the\nrelease  ")
    ask(scope, "conv_b", String.duplicate("long ", 30))
    ask(scope, "conv_a", "And the changelog")
    record(wardrik)

    assert [a, b] = list(scope, %{})

    assert %{
             "agent" => "acme/triage",
             "id" => "conv_a",
             "title" => "Plan the release",
             "sender" => %{"id" => "acme/@maria"},
             "via" => %{"channel" => "slack"},
             "status" => "idle",
             "waiting" => 0
           } = a

    assert a["started_at"] < a["last_message_at"]
    assert %{"id" => "conv_b", "title" => title} = b
    assert String.length(title) == 60
    assert String.ends_with?(title, "…")
    refute Map.has_key?(b, "via")

    assert [%{"id" => "acme/triage", "conversations" => 2, "last_message_at" => last}] =
             run!(scope, "agents.list", %{})["agents"]

    assert last == a["last_message_at"]
  end

  test "finds conversations by agent, sender and title, a page at a time", %{
    fake: fake,
    wardrik: wardrik,
    scope: scope
  } do
    Model.answer(fake, for(_n <- 1..3, do: answer("Done.")))
    define(scope)
    ana = Wardrik.as(wardrik, %Principal{id: "acme/@ana", attributes: %{}})

    ask(scope, "c1", "Invoice for March")
    ask(ana, "c2", "Invoice for April")
    ask(scope, "c3", "Hiring plan")
    record(wardrik)

    assert [%{"id" => "c1"}] = list(scope, %{"query" => "INVOICE"})
    assert [%{"id" => "c2"}] = list(ana, %{"query" => "INVOICE"})
    assert [%{"id" => "c2"} = theirs] = list(scope, %{"sender" => "acme/@ana"})
    assert theirs["participants"] == ["acme/@ana"]
    refute Map.has_key?(theirs, "title")
    assert list(scope, %{"agent" => "acme/other"}) == []

    assert %{"conversations" => [%{"id" => "c3"}, %{"id" => "c2"}], "next" => next} =
             run!(scope, "conversations.list", %{"limit" => 2})

    assert %{"conversations" => [%{"id" => "c1"}], "next" => nil} =
             run!(scope, "conversations.list", %{"limit" => 2, "after" => next})

    assert assert_refused(scope, "conversations.list", %{"after" => "nope"}) == :invalid_request
  end

  test "lets an agent list the conversations it may reach, by title", %{
    fake: fake,
    wardrik: wardrik,
    scope: scope
  } do
    Model.answer(fake, for(_n <- 1..2, do: answer("Done.")))
    define(scope)
    ask(scope, "c1", "Invoice for March")
    ask(scope, "c2", "Hiring plan")
    record(wardrik)

    context =
      Wardrik.Context.new(
        agent_id: "acme/triage",
        conversation: "c2",
        principal: %Principal{id: "acme/@maria"}
      )

    tool =
      context
      |> Wardrik.AgentTools.tools(wardrik: wardrik, reach: :agents)
      |> Enum.find(&(&1.name == "conversations_list"))

    assert {:ok, %{"conversations" => [conversation]}} =
             tool.run.(%{agent: "acme/triage", query: "invoice"}, nil)

    assert %{"agent" => "acme/triage", "id" => "c1", "title" => "Invoice for March"} =
             conversation

    assert conversation
           |> Map.keys()
           |> Enum.sort() == ~w(agent id last_message_at status title waiting)
  end

  test "makes the records that saved conversations lack, and forgets them with their agent", %{
    fake: fake,
    wardrik: wardrik,
    scope: scope
  } do
    Model.answer(fake, [answer("Done.")])
    define(scope)
    ask(scope, "c1", "Check the backups")
    record(wardrik)

    :ok = Conversations.delete_agent(wardrik, "acme/triage")
    assert list(scope, %{}) == []

    :ok = Conversations.catch_up(wardrik)
    assert [%{"id" => "c1", "title" => "Check the backups"}] = list(scope, %{})

    run!(scope, "agent.forget", %{"agent" => "acme/triage"})
    assert list(scope, %{}) == []
  end

  test "keeps a conversation private to the person who starts it directly or by a direct message" do
    maria = %{"sender" => %{"id" => "acme/@maria"}}
    slack = Map.put(maria, "via", %{"channel" => "slack"})

    private = [
      maria,
      Map.put(maria, "via", %{"app" => "tok_1"}),
      Map.put(slack, "private", true)
    ]

    shared = [
      slack,
      Map.put(maria, "via", %{"agent" => "acme/front"}),
      Map.put(maria, "trigger", "daily"),
      %{}
    ]

    for data <- private, do: assert(Access.choose(data) == {:private, ["acme/@maria"]})
    for data <- shared, do: assert(Access.choose(data) == :shared)
  end

  test "reads a record stored before conversations were private, as the rule decides it" do
    json = %{
      "agent" => "acme/triage",
      "id" => "c1",
      "title" => "Plan",
      "started_at" => "2026-12-01T10:00:00Z",
      "last_message_at" => "2026-12-01T10:05:00Z",
      "sender" => %{"id" => "acme/@maria"}
    }

    assert {:ok, %{access: {:private, ["acme/@maria"]}} = record} = Conversations.load(1, json)
    assert Conversations.load(2, Conversations.dump(record)) == {:ok, record}

    room = Map.put(json, "via", %{"channel" => "slack"})
    assert {:ok, %{access: :shared}} = Conversations.load(1, room)
  end

  test "titles a conversation by what the person wrote, not by what their app added", %{
    fake: fake,
    wardrik: wardrik,
    scope: scope
  } do
    Model.answer(fake, [answer("Done.")])
    define(scope)

    send_message(scope, %{
      "conversation" => "conv_page",
      "content" => "Add the Linear server",
      "context" => "The person is on the MCP servers page."
    })

    record(wardrik)

    assert [%{"title" => "Add the Linear server"}] = list(scope, %{})

    assert %{"items" => [%{"kind" => "user", "text" => "Add the Linear server"} | _rest]} =
             run!(scope, "agent.timeline", %{
               "agent" => "acme/triage",
               "conversation" => "conv_page"
             })

    assert [%{"data" => %{"context" => "The person is on the MCP servers page."}}] =
             scope
             |> run!("events.list", %{
               "agents" => ["acme/triage"],
               "types" => ["wardrik.message.created"]
             })
             |> Map.fetch!("events")
  end
end

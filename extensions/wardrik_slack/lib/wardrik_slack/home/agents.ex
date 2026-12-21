defmodule WardrikSlack.Home.Agents do
  @moduledoc """
  The Home tab a channel shows unless its `:home` option names another. See `WardrikSlack.Home`.

    * Each agent the member can use in this channel, with what it's for and what it's doing.
    * Each call those agents are waiting on a person for, with the title of its conversation and
      a link to the thread where it can be approved or denied.
    * The member's 10 most recent conversations with those agents, by title, each with a
      link to its thread when it was held in Slack.

  Everything is read as the member, so they see only what your authorizer lets them read.
  """

  @behaviour WardrikSlack.Home

  alias Wardrik.Chat.Offer
  alias Wardrik.Chat.Workspace
  alias WardrikSlack.API
  alias WardrikSlack.Blocks
  alias WardrikSlack.Home.Request

  @recent 10

  @impl WardrikSlack.Home
  def blocks(%Request{workspace: workspace, member: member}, _opts) do
    case Workspace.member_scope(workspace, member) do
      {:ok, scope} -> page(workspace, scope, Workspace.list_offered_agents(workspace, member))
      {:error, why} -> [Blocks.section(why)]
    end
  end

  defp page(_workspace, _scope, []),
    do: [header("Agents"), Blocks.section("No agents are available to you here yet.")]

  defp page(workspace, scope, offers) do
    {:ok, agents} = Wardrik.Agents.list(scope, agents: Enum.map(offers, & &1.agent))
    waiting = Enum.flat_map(agents, &list_waiting(scope, &1))

    [header("Agents") | Enum.map(offers, &describe_agent(&1, agents, waiting))] ++
      [header("Waiting for a decision") | calls(workspace, scope, waiting)] ++
      [header("Your conversations") | recent(workspace, scope, offers)]
  end

  defp list_waiting(scope, %Wardrik.Agent{id: id, status: :parked}) do
    {:ok, conversations} = Wardrik.Conversations.list(scope, agent: id)

    parked =
      for %Wardrik.Conversation{id: held, title: title, status: :parked} <- conversations,
          do: {id, held, title}

    [{id, nil, nil} | parked]
  end

  defp list_waiting(_scope, _agent), do: []

  defp header(text), do: %{type: "header", text: Blocks.plain(text)}

  defp describe_agent(%Offer{agent: agent} = offer, agents, waiting) do
    status = Enum.find_value(agents, :asleep, &(&1.id == agent and &1.status))

    held =
      Enum.count(waiting, &match?({^agent, conversation, _title} when conversation != nil, &1))

    about = if offer.description, do: "\n" <> Blocks.escape(offer.description), else: ""
    name = Blocks.escape(offer.name || agent)

    Blocks.section("*#{name}* · #{describe_status(status, held)}#{about}")
  end

  defp describe_status(:running, _held), do: "Working"
  defp describe_status(:parked, 1), do: "Waiting on 1 conversation"
  defp describe_status(:parked, 0), do: "Waiting on a person"
  defp describe_status(:parked, held), do: "Waiting on #{held} conversations"
  defp describe_status(:unreadable, _held), do: "Can't be read"
  defp describe_status(_status, _held), do: "Idle"

  defp calls(_workspace, _scope, []), do: [Blocks.section("Nothing is waiting for a decision.")]

  defp calls(workspace, scope, waiting) do
    for {agent, conversation, title} <- waiting,
        {:ok, %Wardrik.Agent{interrupts: interrupts}} <-
          [Wardrik.Agent.read(scope, agent, conversation: conversation)],
        link = link(workspace, conversation, "Open the thread to decide"),
        interrupt <- interrupts,
        do: Blocks.section("#{describe_title(title)}#{describe_call(interrupt)}#{link}")
  end

  defp describe_title(nil), do: ""
  defp describe_title(title), do: "*#{Blocks.escape(title)}*\n"

  defp describe_call(interrupt) do
    name = Blocks.escape(interrupt.name || "the model")
    "`#{name}`  #{Blocks.escape(interrupt.message)}"
  end

  defp recent(workspace, scope, offers) do
    names = Map.new(offers, &{&1.agent, &1.name || &1.agent})
    {:ok, conversations} = Wardrik.Conversations.list(scope, sender: scope.principal.id)

    conversations
    |> Enum.filter(&Map.has_key?(names, &1.agent))
    |> Enum.take(@recent)
    |> Enum.map(&describe_conversation(workspace, &1, names))
    |> show_recent()
  end

  defp describe_conversation(workspace, conversation, names) do
    link = link(workspace, conversation.id, "Open the thread")
    agent = Map.fetch!(names, conversation.agent)
    Blocks.section("*#{Blocks.escape(conversation.title)}* · #{Blocks.escape(agent)}#{link}")
  end

  defp show_recent([]), do: [Blocks.section("You have no conversations with these agents yet.")]
  defp show_recent(sections), do: sections

  # A call in an agent's own conversation is asked about in a notice, which has no thread to link.
  defp link(workspace, conversation, text) do
    with {:ok, room: room, thread: thread} <- Workspace.locate(workspace, conversation),
         {:ok, %{"permalink" => url}} <-
           API.read_in(workspace, "chat.getPermalink", %{channel: room, message_ts: thread}) do
      "\n<#{url}|#{text}>"
    else
      _unlinked -> ""
    end
  end
end

defmodule WardrikDaemon.ChannelMembersTest do
  use ExUnit.Case, async: true

  import WardrikDaemon.Test

  alias Wardrik.Chat.Identities.Request
  alias Wardrik.Chat.Member
  alias Wardrik.Chat.Offer
  alias Wardrik.Chat.Workspace
  alias Wardrik.Principal
  alias WardrikDaemon.ChannelMembers
  alias WardrikDaemon.Client
  alias WardrikDaemon.Tokens

  @ana %Member{id: "U1", name: "Ana"}
  @li %Member{id: "U7", name: "Li", email: "Li@Acme.com"}
  @stranger %Member{id: "U9", name: "Stranger", email: "stranger@globex.com"}

  setup context do
    port = free_port()

    context =
      context
      |> dirs()
      |> Map.put(:url, "http://127.0.0.1:#{port}")

    write(context, "config.yaml", """
    org: acme
    http: {port: #{port}}
    web: {enabled: false}
    defaults: {model: #{model()}}
    roles:
      reader: {rules: [{verbs: [read, events], kinds: [agent]}]}
      asker: {rules: [{verbs: [read, ask], kinds: [agent]}]}
    bindings:
      - {org: acme, role: asker, subjects: [group:team]}
      - {org: acme, role: reader, subjects: [user:acme/@ana, user:acme/@li]}
    channels:
      slack: {type: slack, token: xoxb-1, signing_secret: s, members: {U1: user:acme/@ana}, domains: {acme.com: acme}}
      staff: {type: slack, token: xoxb-2, signing_secret: s, members: {U5: user:acme/@bo}, domains: {acme.com: acme}, member_groups: [team]}
    """)

    write(context, "agents/triage.md", "---\nchannels: [slack]\n---\nTriages.\n")

    write(
      context,
      "agents/books.md",
      "---\nchannels: [slack]\ndisplay_name: Bookkeeper\n---\nKeeps the books.\n"
    )

    start_daemon(context)
  end

  defp workspace(context, name) do
    {:ok, {adapter, opts}} = Wardrik.Operations.Channels.fetch(context.wardrik, name)
    channel = Wardrik.Chat.channel(adapter, opts)
    {:ok, workspace} = Wardrik.Chat.workspace(channel, "T1")
    workspace
  end

  test "maps a member by ID, then by their email address's domain, and refuses anyone else" do
    members = %{"U9" => "acme/@ana"}
    domains = %{"acme.com" => "acme"}
    request = %Request{channel: "slack", workspace: "T1", member: "U9", name: "Stranger"}

    assert {:error, why} =
             ChannelMembers.identify(request, members: %{}, domains: domains, member_groups: [])

    assert why =~ "channels.slack.members"

    joining = "Link your account at https://example.com/link."

    assert {:error, ^joining} =
             ChannelMembers.identify(request, members: %{}, domains: domains, joining: joining)

    assert {:ok, %Principal{id: "acme/@ana", attributes: %{name: "Stranger", groups: []}}} =
             ChannelMembers.identify(request,
               members: members,
               domains: domains,
               member_groups: []
             )

    by_email = %{request | email: "ANA@acme.com"}

    assert {:ok, %Principal{id: "acme/@ana"}} =
             ChannelMembers.identify(by_email, members: %{}, domains: domains, member_groups: [])

    for email <- ["ana@globex.com", "ana@sub.acme.com", "a:b@acme.com", "not-an-address"] do
      assert {:error, _why} =
               ChannelMembers.identify(%{request | email: email},
                 members: %{},
                 domains: domains,
                 member_groups: []
               )
    end
  end

  test "a mapped member acts as their user, so that user's bindings decide", context do
    slack = workspace(context, "slack")

    for member <- [@ana, @li] do
      assert {:ok, %Wardrik.Scope{} = scope} = Workspace.member_scope(slack, member)
      assert {:ok, %Wardrik.Agent{}} = Wardrik.Agent.read(scope, id(context, "acme", "triage"))

      assert {:error, %Wardrik.Error{type: :forbidden}} =
               Wardrik.Agent.ask(scope, id(context, "acme", "triage"), content: "Hi")
    end

    assert {:ok, %Wardrik.Scope{principal: %Principal{id: "acme/@li"}}} =
             Workspace.member_scope(slack, @li)

    assert {:error, why} = Workspace.member_scope(slack, @stranger)
    assert why =~ "Ask an admin"
    assert Wardrik.Chat.Workspace.list_offered_agents(slack, @stranger) == []
  end

  test "a channel's groups give each mapped member the groups' roles, and no one else", context do
    staff = workspace(context, "staff")
    triage = id(context, "acme", "triage")

    for member <- [%Member{id: "U5", name: "Bo"}, @li] do
      assert {:ok, scope} = Workspace.member_scope(staff, member)
      assert scope.principal.attributes.groups == ["team"]
      assert {:ok, _message} = Wardrik.Agent.ask(scope, triage, content: "Hi")
    end

    assert {:error, _why} = Workspace.member_scope(staff, @stranger)
  end

  test "offers agents by their display names, or else by their names", context do
    slack = workspace(context, "slack")
    triage = id(context, "acme", "triage")
    books = id(context, "acme", "books")

    offered =
      slack
      |> Workspace.list_offered_agents(@ana)
      |> Map.new(&{&1.agent, &1.name})

    assert offered == %{triage => "triage", books => "Bookkeeper"}
    assert %Offer{name: "triage"} = Workspace.describe_agent(slack, triage)
  end

  test "lists agents by their display names, or else their names", context do
    {:ok, %{secret: secret}} =
      Tokens.create(context.daemon_store,
        name: "names",
        subject: "user:acme/@ana",
        expires: DateTime.add(DateTime.utc_now(), 1, :hour)
      )

    ana = %Client{url: context.url, secret: secret}
    {:ok, %{"agents" => listed}} = Client.run(ana, "agents.list", %{})
    {:ok, %{"agents" => found}} = Client.run(ana, "agents.find", %{"owner" => "acme"})

    for agents <- [listed, found] do
      names =
        agents
        |> Enum.map(& &1["display_name"])
        |> Enum.sort()

      assert names == ["Bookkeeper", "triage"]
    end
  end
end

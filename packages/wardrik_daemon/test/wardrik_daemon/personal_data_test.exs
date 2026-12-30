defmodule WardrikDaemon.PersonalDataTest do
  use ExUnit.Case, async: true

  import WardrikDaemon.Test

  alias Wardrik.Testing.Model
  alias Wardrik.Workflows.Records
  alias Wardrik.Workflows.Run
  alias WardrikDaemon.Client
  alias WardrikDaemon.Tokens

  setup context do
    context = fake_model(dirs(context))
    port = free_port()

    write(context, "config.yaml", """
    org: payments
    orgs: {growth: {}}
    http: {port: #{port}}
    web: {enabled: false}
    allow_private_urls: true
    #{context.models}
    defaults: {model: #{model()}}
    roles:
      asker: {rules: [{verbs: [ask, read, events], kinds: [agent]}]}
    bindings:
      - {org: growth, role: asker, subjects: [user:growth/@cust_42, user:growth/@cust_43]}
      - {org: growth, role: admin, subjects: [user:growth/@boss]}
      - {org: growth, role: operator, subjects: [user:growth/@gus]}
      - {org: "*", role: admin, subjects: [user:payments/@ops]}
    """)

    write(
      context,
      "agents/front.md",
      "---\norg: growth\ndescription: Answers.\n---\nYou answer.\n"
    )

    context = start_daemon(context)
    Model.answer(context.fake, fn _request -> Model.text("Noted.") end)

    events =
      context.wardrik
      |> Wardrik.Instance.fetch!()
      |> Wardrik.events()

    :ok = Wardrik.EventLog.subscribe(events, :all)
    url = "http://127.0.0.1:#{port}"
    app = app_client(context, url)

    Map.merge(context, %{
      url: url,
      app: app,
      front: id(context, "growth", "front")
    })
  end

  defp client(context, subject) do
    {:ok, %{secret: secret}} =
      Tokens.create(context.daemon_store,
        name: "test",
        subject: subject,
        expires: DateTime.add(DateTime.utc_now(), 1, :hour)
      )

    %Client{url: context.url, secret: secret}
  end

  defp app_client(context, url) do
    {:ok, %{secret: secret}} =
      Tokens.create(context.daemon_store,
        name: "shop",
        subject: "app:growth",
        expires: DateTime.add(DateTime.utc_now(), 1, :hour)
      )

    %Client{url: url, secret: secret}
  end

  defp acting(context, person),
    do: %{context.app | req_options: [headers: [{"wardrik-user", person}]]}

  defp until(type) do
    receive do
      {Wardrik.EventLog, _log, %{"type" => ^type} = event} -> event
      {Wardrik.EventLog, _log, _event} -> until(type)
    after
      10_000 -> flunk("No #{type} came.")
    end
  end

  defp ask(client, agent, conversation, text) do
    {:ok, _answer} =
      Client.run(client, "agent.ask", %{
        "agent" => agent,
        "conversation" => conversation,
        "content" => text
      })

    until("wardrik.run.completed")
  end

  defp seed(context, name) do
    person = acting(context, name)
    owner = "growth/@" <> name

    {:ok, %{"id" => own}} =
      Client.run(person, "agents.create", %{
        "owner" => "me",
        "name" => "assistant-" <> name,
        "model" => model()
      })

    ask(person, own, "mine-" <> name, "The address of #{name} is 1 Main St.")
    direct = client(context, "user:" <> owner)
    ask(direct, context.front, "private-" <> name, "Help #{name} with an order.")
    put_digest(context, "private-" <> name, "Help #{name} with an order, in short.")

    {:ok, _secret} =
      Client.run(person, "secrets.put", %{
        "owner" => "me",
        "name" => "SHOP_KEY",
        "value" => "secret-value-of-" <> name,
        "purpose" => "api_key"
      })

    {:ok, _file} =
      Client.run(person, "knowledge.put", %{
        "owner" => "me",
        "path" => "notes.md",
        "content" => "Likes tea, says #{name}."
      })

    {:ok, _target} =
      Client.run(person, "notify_targets.put", %{
        "owner" => "me",
        "name" => "orders",
        "url" => "http://127.0.0.1:9/" <> name
      })

    {:ok, %{secret: _token}} =
      Tokens.create(context.daemon_store,
        name: "laptop-" <> name,
        subject: "user:" <> owner,
        expires: DateTime.add(DateTime.utc_now(), 1, :hour)
      )

    put_run(context, "wfr_" <> name, owner)
    %{client: person, owner: owner, agent: own}
  end

  defp put_digest(context, conversation, content) do
    wardrik = Wardrik.Instance.fetch!(context.wardrik)

    {:ok, _version} =
      Wardrik.Workspace.Files.write(wardrik.store,
        tree: Wardrik.Workspace.Agents.tree(context.front),
        path: "digests/#{conversation}.md",
        file: %Wardrik.Workspace.File{
          content: "---\nconversation: #{conversation}\nthrough: msg_1\n---\n\n#{content}\n",
          by: context.front,
          at: DateTime.utc_now()
        },
        version: nil
      )

    :ok = Wardrik.Digest.move_files(wardrik)
  end

  defp put_run(context, id, owner) do
    fields = %{
      "name" => "follow-up",
      "jobs" => %{"note" => %{"runs-on" => "box", "steps" => [%{"run" => "true"}]}}
    }

    {:ok, workflow} = Wardrik.Workflow.decode(fields)

    run =
      Run.new(id,
        title: workflow.name,
        workflow: workflow,
        source: fields,
        owner: owner,
        principal: %Wardrik.Principal{id: owner},
        inputs: %{"order" => "42"},
        event: nil,
        at: DateTime.utc_now()
      )

    wardrik = Wardrik.Instance.fetch!(context.wardrik)
    :ok = Records.put(wardrik, run)
    :ok = Records.put_result(wardrik, id <> "/note/1/0", %{"done" => true})
  end

  defp read_store(context) do
    root = String.replace_suffix(context.daemon_store.scope, "wardrik_daemon", "")

    decoded =
      context.daemon_store
      |> WardrikDaemon.Dump.read()
      |> Enum.map(&JSON.decode!/1)

    for %{"key" => key} = line <- decoded,
        String.starts_with?(key, root),
        do: {key, JSON.encode!(line)}
  end

  defp export(client, owner) do
    parts = :ets.new(:parts, [:ordered_set, :public])

    :ok =
      Client.export_data(client, owner, fn part ->
        :ets.insert(parts, {System.unique_integer([:monotonic]), part})
      end)

    parts
    |> :ets.tab2list()
    |> Enum.map_join(fn {_at, part} -> part end)
    |> String.split("\n", trim: true)
    |> Enum.map(&JSON.decode!/1)
  end

  test "exports a person's data as lines, with secret names but never their values", context do
    cust_42 = seed(context, "cust_42")
    _cust_43 = seed(context, "cust_43")

    lines = export(cust_42.client, "me")

    assert [%{"wardrik_personal_data" => 1, "person" => "growth/@cust_42"} | _rest] = lines
    assert List.last(lines) == %{"end" => true}
    types = MapSet.new(lines, & &1["type"])

    for type <- ~w(token agent conversation secret knowledge run audit),
        do: assert(type in types, "no #{type} line in the export")

    text = JSON.encode!(lines)
    assert text =~ "1 Main St"
    assert text =~ "Help cust_42 with an order."
    assert Enum.any?(lines, &(&1["digest"] && &1["digest"] =~ "an order, in short."))
    assert text =~ "Likes tea"
    assert %{"name" => "SHOP_KEY", "kind" => _kind} = Enum.find(lines, &(&1["type"] == "secret"))
    refute text =~ "secret-value-of"
    refute text =~ "wdk_"
    refute text =~ "cust_43"
  end

  test "erases a person's data, leaves another's, and removes nothing the second time", context do
    cust_42 = seed(context, "cust_42")
    cust_43 = seed(context, "cust_43")
    before = read_store(context)
    assert Enum.any?(before, fn {_key, value} -> value =~ "address of cust_42" end)

    assert {:ok, %{"person" => "growth/@cust_42", "removed" => removed, "kept" => []}} =
             Client.run(cust_42.client, "person.erase", %{"owner" => "me"})

    assert %{
             "agents" => 1,
             "conversations" => 1,
             "secrets" => 1,
             "knowledge" => 1,
             "owned" => 1,
             "runs" => 1,
             "tokens" => 2
           } = removed

    left = read_store(context)

    for {key, value} <- left do
      refute value =~ "address of cust_42", "#{key} still holds what cust_42 wrote"
      refute value =~ "Help cust_42", "#{key} still holds what cust_42 wrote"
      refute value =~ "Likes tea, says cust_42", "#{key} still holds cust_42's knowledge"
      refute key =~ cust_42.agent, "#{key} is still kept for cust_42's agent"
      refute key =~ "wfr_cust_42", "#{key} is still kept for cust_42's run"
    end

    mentions =
      for {key, value} <- left,
          value =~ "cust_42",
          not String.contains?(key, "wardrik_audit"),
          do: key

    assert mentions == []
    assert Enum.any?(left, fn {_key, value} -> value =~ "says cust_43" end)
    assert Enum.any?(left, fn {_key, value} -> value =~ "Help cust_43" end)

    assert {:ok, %{"definition" => _definition}} =
             Client.run(cust_43.client, "agent.definition", %{"agent" => cust_43.agent})

    assert {:ok, %{"removed" => again}} =
             Client.run(cust_42.client, "person.erase", %{"owner" => "me"})

    assert Enum.all?(again, fn {_kind, count} -> count == 0 end)
  end

  test "the audit records an erasure with counts, and no entry carries what anyone wrote",
       context do
    cust_42 = seed(context, "cust_42")
    {:ok, _erasure} = Client.run(cust_42.client, "person.erase", %{"owner" => "me"})

    events =
      context.wardrik
      |> Wardrik.Instance.fetch!()
      |> Wardrik.events()

    %{events: audit} = Wardrik.EventLog.audit(events, after: 0, limit: 1000)
    text = JSON.encode!(audit)

    assert %{"data" => %{"person" => %{"id" => "growth/@cust_42", "removed" => %{"agents" => 1}}}} =
             Enum.find(audit, &(&1["type"] == "wardrik.person.erased"))

    refute text =~ "1 Main St"
    refute text =~ "Help cust_42"
    refute text =~ "Likes tea"
    refute text =~ "secret-value-of"
  end

  test "the person, an app acting for them and an org admin may export and erase", context do
    _cust_42 = seed(context, "cust_42")
    person = client(context, "user:growth/@cust_42")
    boss = client(context, "user:growth/@boss")
    gus = client(context, "user:growth/@gus")
    other = acting(context, "cust_43")

    assert [%{"person" => "growth/@cust_42"} | _rest] = export(person, "me")
    assert [%{"person" => "growth/@cust_42"} | _rest] = export(boss, "growth/@cust_42")

    for someone <- [gus, other] do
      assert {:error, "not_found", _message} =
               Client.export_data(someone, "growth/@cust_42", fn _part -> :ok end)

      assert {:error, "not_found", _message} =
               Client.run(someone, "person.erase", %{"owner" => "growth/@cust_42"})
    end

    assert {:ok, %{"removed" => %{"agents" => 1}}} =
             Client.run(boss, "person.erase", %{"owner" => "growth/@cust_42"})
  end

  test "an org or the deployment holds no personal data of its own", context do
    ops = client(context, "user:payments/@ops")

    for owner <- ["growth", "deployment"] do
      assert {:error, "invalid_request", message} =
               Client.run(ops, "person.erase", %{"owner" => owner})

      assert message =~ "isn't a person"
    end
  end

  test "keeps a shared conversation the person started, and says how to delete it", context do
    wardrik = Wardrik.Instance.fetch!(context.wardrik)

    :ok =
      Wardrik.Operations.Conversations.start(wardrik, {context.front, "room 1"}, %{
        "message" => %{
          "role" => "user",
          "parts" => [%{"type" => "text", "content" => "Hi, everyone."}]
        },
        "sender" => %{"id" => "growth/@cust_42"},
        "via" => %{"channel" => "chat"}
      })

    person = client(context, "user:growth/@cust_42")

    assert {:ok, %{"kept" => [%{"what" => what, "reason" => reason}]}} =
             Client.run(person, "person.erase", %{"owner" => "me"})

    assert what =~ "room 1"
    assert reason =~ "wardrik agent clear #{context.front} --conversation room 1"
  end

  test "keeps an agent a file declares, and says how to remove it", context do
    write(
      context,
      "agents/diary.md",
      "---\nowner: growth/@cust_42\ndescription: Keeps a diary.\n---\nYou keep a diary.\n"
    )

    ops = client(context, "user:payments/@ops")
    {:ok, _reloaded} = Client.run(ops, "deployment.reload", %{})

    assert {:ok, %{"kept" => [%{"what" => what, "reason" => reason}]}} =
             Client.run(ops, "person.erase", %{"owner" => "growth/@cust_42"})

    assert what =~ "diary"
    assert reason =~ "Delete the file"
  end

  test "an MCP client gets no tool for a person's data", context do
    ids = Enum.map(WardrikDaemon.Operations.list(), & &1.id)
    assert "person.erase" in ids

    names =
      %{}
      |> WardrikDaemon.Operations.new(context.admin)
      |> WardrikDaemon.Operations.build_tools()
      |> Enum.map(& &1.name)

    refute Enum.any?(names, &String.starts_with?(&1, "person_"))
  end
end

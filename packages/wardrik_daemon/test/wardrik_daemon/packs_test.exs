defmodule WardrikDaemon.PacksTest do
  use ExUnit.Case, async: true

  import WardrikDaemon.Test

  alias WardrikDaemon.Client
  alias WardrikDaemon.Pack

  @watch %{
    "pack.yaml" => """
    name: release-watch
    version: 0.2.0
    summary: Reads new releases, and says which ones change your work.
    wardrik: 0.1.16

    inputs:
      - name: work
        ask: What do you build?
        example: A Phoenix app.
      - name: projects
        ask: Which repositories?
        default: phoenixframework/phoenix

    first_ask:
      agent: release-watch
      message: Set your releases trigger from WATCHING.md.
    """,
    "README.md" => "# release-watch\n",
    "agents/release-watch.md" => """
    ---
    description: Reads new releases.
    tools: [self/*, files]
    context: [WATCHING.md]
    policy: release-watch
    triggers:
      - name: open-items
        every: "0 8 * * 1"
        timezone: "{{timezone}}"
        prompt: Check each open item.
    ---
    You watch the projects that {{work}} depends on.
    """,
    "policies/release-watch.yaml" => """
    allow: [self_trigger_set, write_file(WATCHING.md)]
    deny:
      delete_file: Notes are kept.
    default: {read_only: allow, else: ask}
    budget: {tokens: 500000, per: day, on_exhausted: deny}
    """,
    "files/release-watch/WATCHING.md" => "# Watching\n\n{{projects}}\n"
  }

  @research %{
    "pack.yaml" => """
    name: weekly-research
    version: 0.2.0
    summary: Researches one question a week.
    wardrik: 0.1.16

    needs:
      secrets:
        - name: SEARCH_KEY
          for: api_key
          ask: A search API key.
        - name: HOOK_SECRET
          generate: true
      accounts:
        mail:
          about: A mail account.
          app: gmail
          many: true
    """,
    "agents/weekly-research.md" => """
    ---
    tools: [mail/*, files]
    policy: weekly-research
    ---
    You read {{accounts.mail}}.
    """,
    "policies/weekly-research.yaml" =>
      "default: {read_only: allow, else: ask}\nbudget: {tokens: 1000, per: week}\n"
  }

  describe "Pack" do
    test "reads a pack, and fills its placeholders" do
      assert {:ok, pack} = Pack.read(@watch)
      assert Pack.input_names(pack) == ["work", "projects"]

      assert {:ok, rendered} =
               Pack.render(pack, %{"work" => "a shop", "timezone" => "Europe/Berlin"})

      assert {:ok, [agent]} = Pack.agents(rendered)
      assert agent.name == "release-watch"
      assert agent.instructions == "You watch the projects that a shop depends on."
      assert [%{"timezone" => "Europe/Berlin"}] = agent.fields["triggers"]

      assert {:ok, [{"release-watch", %{"budget" => %{"tokens" => 500_000}}}]} =
               Pack.policies(rendered)

      assert [
               %{
                 agent: "release-watch",
                 path: "WATCHING.md",
                 content: "# Watching\n\n<projects>\n"
               }
             ] =
               Pack.files(rendered)
    end

    test "refuses a pack without its name and version" do
      assert {:error, "has no pack.yaml"} = Pack.read(%{"agents/a.md" => "hi"})

      assert {:error, "has a pack.yaml without its name and version"} =
               Pack.read(%{"pack.yaml" => "name: a"})
    end
  end

  describe "the HTTP API" do
    setup context do
      context =
        context
        |> dirs()
        |> fake_model()

      port = free_port()

      write(context, "config.yaml", """
      org: payments
      http: {port: #{port}}
      web: {enabled: false}
      defaults: {model: #{model()}}
      #{context.models}
      """)

      context = start_daemon(context)
      admin = %Client{url: "http://127.0.0.1:#{port}", secret: secret(context, "user:admin")}
      Map.put(context, :admin, admin)
    end

    test "previews a pack without saving anything, then installs it", context do
      input = %{"owner" => "payments", "files" => @watch, "answers" => %{"work" => "a shop"}}

      assert {:ok, preview} = Client.run(context.admin, "packs.preview", input)
      assert preview["name"] == "release-watch"
      assert [%{"name" => "release-watch", "policy" => "release-watch"}] = preview["agents"]
      assert preview["missing"] == %{"inputs" => [], "secrets" => [], "accounts" => []}
      assert preview["saves"] == [%{"operation" => "policies.put", "name" => "release-watch"}]

      assert {:ok, %{"agents" => []}} =
               Client.run(context.admin, "agents.find", %{"owner" => "payments"})

      Wardrik.Testing.Model.answer(context.fake, [Wardrik.Testing.Model.text("Trigger set.")])

      assert {:ok, %{"agents" => [%{"name" => "release-watch", "id" => id}], "saved" => saved}} =
               Client.run(context.admin, "packs.install", input)

      assert Enum.map(saved, & &1["operation"]) ==
               ~w(policies.put agents.create agent.file_put agent.ask)

      assert {:ok, %{"definition" => definition}} =
               Client.run(context.admin, "agent.definition", %{"agent" => id})

      assert definition["policy"] == "release-watch"
      assert [%{"name" => "open-items", "timezone" => "Etc/UTC"}] = definition["triggers"]

      assert {:ok, %{"content" => "# Watching\n\nphoenixframework/phoenix\n"}} =
               Client.run(context.admin, "agent.file", %{"agent" => id, "path" => "WATCHING.md"})

      assert {:error, "conflict", message} = Client.run(context.admin, "packs.install", input)
      assert message =~ "agents: release-watch"
    end

    test "saves the secrets a pack asks for and generates, and maps account slots to servers",
         context do
      input = %{"owner" => "payments", "files" => @research}

      assert {:ok, preview} = Client.run(context.admin, "packs.preview", input)

      assert preview["missing"] == %{
               "inputs" => [],
               "secrets" => ["SEARCH_KEY"],
               "accounts" => ["mail"]
             }

      assert {:error, "invalid_request", message} =
               Client.run(context.admin, "packs.install", input)

      assert message =~ "secrets: SEARCH_KEY"

      assert {:ok, %{"agents" => []}} =
               Client.run(context.admin, "agents.find", %{"owner" => "payments"})

      input =
        Map.merge(input, %{
          "secrets" => %{"SEARCH_KEY" => "key-1"},
          "accounts" => %{"mail" => ["mail_work", "mail_home"]}
        })

      assert {:ok, %{"agents" => [%{"id" => id}], "saved" => saved}} =
               Client.run(context.admin, "packs.install", input)

      assert %{"operation" => "secrets.put", "name" => "HOOK_SECRET"} in saved
      assert %{"operation" => "secrets.put", "name" => "SEARCH_KEY"} in saved

      assert {:ok, %{"secrets" => secrets}} =
               Client.run(context.admin, "secrets.list", %{"owner" => "payments"})

      names = Enum.map(secrets, & &1["name"])
      assert Enum.sort(names) == ["HOOK_SECRET", "SEARCH_KEY"]

      assert {:ok, %{"definition" => definition}} =
               Client.run(context.admin, "agent.definition", %{"agent" => id})

      assert definition["tools"] == ["mail_work/*", "mail_home/*", "files"]
      assert definition["instructions"] == "You read mail_work, mail_home."
    end

    test "refuses a pack with local settings", context do
      files =
        Map.update!(@watch, "pack.yaml", &(&1 <> "needs:\n  local:\n    harnesses: [claude]\n"))

      input = %{"owner" => "payments", "files" => files, "answers" => %{"work" => "a shop"}}

      assert {:error, "invalid_request", message} =
               Client.run(context.admin, "packs.install", input)

      assert message =~ "config.yaml holds: harnesses"
    end
  end

  defp secret(context, subject) do
    {:ok, %{secret: secret}} =
      WardrikDaemon.Tokens.create(context.daemon_store,
        name: "test",
        subject: subject,
        expires: DateTime.add(DateTime.utc_now(), 1, :hour)
      )

    secret
  end
end

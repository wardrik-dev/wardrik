defmodule WardrikDaemon.PacksTest do
  use ExUnit.Case, async: true

  import WardrikDaemon.Test

  alias Wardrik.Testing.Model
  alias WardrikDaemon.Client
  alias WardrikDaemon.Pack

  @moduletag :capture_log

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
    "files/release-watch/WATCHING.md" => "# Watching\n\n{{projects}}\n",
    "workflows/weekly-review.yaml" => """
    on:
      schedule:
        - cron: "0 9 * * 1"
          timezone: "{{timezone}}"
    jobs:
      review:
        steps:
          - agent: release-watch
            prompt: Which releases of {{projects}} change {{work}}?
    """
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
          server: {gated: [SEND_*], except: [ADMIN_*]}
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

  @team %{
    "pack.yaml" => """
    name: team
    version: 0.1.0
    summary: A lead and a writer.
    wardrik: 0.1.16

    needs:
      notify_targets:
        reports: {agent: lead, conversation: reports}
      local:
        workspace:
          shared:
            agent:writer: {write: [agent:lead]}
        bindings:
          - {org: payments, role: reader, subjects: [agent:lead, user:payments/@ana]}

    first_ask:
      agent: lead
      message: Hello.
    """,
    "agents/lead.md" => """
    ---
    policy: lead
    workspace:
      shared:
        drafts: {agent: agent:writer, mode: write}
    ---
    You lead.
    """,
    "agents/writer.md" => """
    ---
    policy: writer
    notify: {to: [reports], on: [finished]}
    ---
    You write.
    """,
    "policies/lead.yaml" => "budget: {tokens: 1000, per: day}\n",
    "policies/writer.yaml" => "budget: {tokens: 1000, per: day}\n",
    "files/writer/STYLE.md" => "Plain.\n",
    "workflows/draft.yaml" => """
    jobs:
      write:
        steps:
          - {agent: writer, prompt: Write it.}
      check:
        needs: write
        steps:
          - {agent: lead, prompt: "Check ${{ needs.write.outputs.text }} for {{org}}."}
    """
  }

  describe "Pack" do
    test "reads a pack, and fills its placeholders" do
      assert {:ok, pack} = Pack.read(@watch)
      assert Pack.input_names(pack) == ["work", "projects"]

      assert {:ok, rendered} =
               Pack.render(pack, %{"work" => "a shop", "timezone" => "Europe/Berlin"})

      assert [agent] = rendered.agents
      assert agent.name == "release-watch"
      assert agent.instructions == "You watch the projects that a shop depends on."
      assert [%{"timezone" => "Europe/Berlin"}] = agent.fields["triggers"]

      assert [{"release-watch", %{"budget" => %{"tokens" => 500_000}}}] = rendered.policies

      assert [
               %{
                 agent: "release-watch",
                 path: "WATCHING.md",
                 content: "# Watching\n\n<projects>\n"
               }
             ] =
               Pack.files(rendered)
    end

    test "renames every agent, policy and notify target, and each place the pack names them" do
      {:ok, pack} = Pack.read(@team)
      assert {:ok, renamed} = Pack.render(pack, %{"org" => "payments"}, prefix: "mine-")

      assert [lead, writer] = renamed.agents
      assert lead.name == "mine-lead"
      assert lead.fields["policy"] == "mine-lead"
      assert lead.fields["workspace"]["shared"]["drafts"]["agent"] == "agent:mine-writer"
      assert writer.fields["notify"]["to"] == ["mine-reports"]
      assert Enum.map(renamed.policies, &elem(&1, 0)) == ["mine-lead", "mine-writer"]
      assert [%{agent: "mine-writer", path: "STYLE.md"}] = Pack.files(renamed)

      needs = Pack.needs(renamed)

      assert needs["notify_targets"] == %{
               "mine-reports" => %{"agent" => "mine-lead", "conversation" => "reports"}
             }

      assert needs["local"]["workspace"]["shared"] == %{
               "agent:mine-writer" => %{"write" => ["agent:mine-lead"]}
             }

      assert [%{"subjects" => ["agent:mine-lead", "user:payments/@ana"]}] =
               needs["local"]["bindings"]

      assert renamed.manifest["first_ask"]["agent"] == "mine-lead"

      assert [{"mine-draft", %{"name" => "mine-draft", "jobs" => jobs}}] = renamed.workflows
      assert [%{"agent" => "mine-writer"}] = jobs["write"]["steps"]

      assert [
               %{
                 "agent" => "mine-lead",
                 "prompt" => "Check ${{ needs.write.outputs.text }} for payments."
               }
             ] =
               jobs["check"]["steps"]
    end

    test "names the agent of a one-agent pack, and refuses as for a pack of more" do
      {:ok, watch} = Pack.read(@watch)
      assert {:ok, renamed} = Pack.render(watch, %{}, as: "deps")
      assert [%{name: "deps", fields: %{"policy" => "deps"}}] = renamed.agents
      assert [{"deps", _policy}] = renamed.policies
      assert renamed.manifest["first_ask"]["agent"] == "deps"

      {:ok, team} = Pack.read(@team)
      assert {:error, message} = Pack.render(team, %{}, as: "deps")
      assert message =~ "give prefix instead"
      assert {:error, message} = Pack.render(watch, %{}, as: "deps", prefix: "mine-")
      assert message =~ "as or prefix, not both"
    end

    test "refuses a pack without its name and version" do
      assert {:error, "has no pack.yaml"} = Pack.read(%{"agents/a.md" => "hi"})

      assert {:error, "has a pack.yaml without its name and version"} =
               Pack.read(%{"pack.yaml" => "name: a"})
    end

    test "refuses an account whose server lists a setting other than gated and except" do
      manifest = """
      name: a
      version: 0.1.0
      needs:
        accounts:
          github:
            app: github
            server: {gated: [create_*], except: [delete_*], trusted: true, only: [get_*]}
      """

      assert {:error, message} = Pack.read(%{"pack.yaml" => manifest})
      assert message =~ "sets accounts.github.server.only, accounts.github.server.trusted."
      assert message =~ "may list only gated and except"

      allowed = String.replace(manifest, ", trusted: true, only: [get_*]", "")
      assert {:ok, _pack} = Pack.read(%{"pack.yaml" => allowed})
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
      allow_private_urls: true
      defaults: {model: #{model()}}
      mcp:
        search: {url: "http://127.0.0.1:1/search", gated: [SEND_*]}
      roles:
        watcher: {rules: [{verbs: [read], kinds: [agent]}]}
      bindings:
        - {org: payments, role: watcher, subjects: [agent:mine-release-watch]}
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

      assert preview["missing"] == %{
               "inputs" => [],
               "secrets" => [],
               "accounts" => [],
               "servers" => [],
               "credentials" => [],
               "channels" => [],
               "local" => []
             }

      assert preview["saves"] == [%{"operation" => "policies.put", "name" => "release-watch"}]
      assert [%{"name" => "weekly-review"}] = preview["workflows"]

      assert {:ok, %{"agents" => []}} =
               Client.run(context.admin, "agents.find", %{"owner" => "payments"})

      Model.answer(context.fake, [Model.text("Trigger set.")])

      assert {:ok, %{"agents" => [%{"name" => "release-watch", "id" => id}], "saved" => saved}} =
               Client.run(context.admin, "packs.install", input)

      assert Enum.map(saved, & &1["operation"]) ==
               ~w(policies.put agents.create agent.file_put workflows.put agent.ask)

      assert {:ok, %{"definition" => definition}} =
               Client.run(context.admin, "agent.definition", %{"agent" => id})

      assert definition["policy"] == "release-watch"
      assert [%{"name" => "open-items", "timezone" => "Etc/UTC"}] = definition["triggers"]

      assert {:ok, %{"content" => "# Watching\n\nphoenixframework/phoenix\n"}} =
               Client.run(context.admin, "agent.file", %{"agent" => id, "path" => "WATCHING.md"})

      workflow = %{"owner" => "payments", "name" => "weekly-review"}

      assert {:ok, %{"workflow" => %{"on" => on, "jobs" => %{"review" => review}}}} =
               Client.run(context.admin, "workflows.get", workflow)

      assert on["schedule"] == [%{"cron" => "0 9 * * 1", "timezone" => "Etc/UTC"}]

      assert [%{"prompt" => "Which releases of phoenixframework/phoenix change a shop?"}] =
               review["steps"]

      assert {:error, "conflict", message} = Client.run(context.admin, "packs.install", input)
      assert message =~ "agents: release-watch"
      assert message =~ "workflows: weekly-review"

      broken =
        Map.put(@watch, "workflows/weekly-review.yaml", "jobs:\n  review: {needs: nowhere}\n")

      again = Map.merge(input, %{"files" => broken, "prefix" => "again-"})

      assert {:error, "invalid_request", message} =
               Client.run(context.admin, "packs.install", again)

      assert message =~ "The workflow again-weekly-review doesn't read, so nothing was saved"
    end

    test "saves the secrets a pack asks for and generates, and maps account slots to servers",
         context do
      input = %{"owner" => "payments", "files" => @research}

      assert {:ok, preview} = Client.run(context.admin, "packs.preview", input)

      assert preview["missing"] == %{
               "inputs" => [],
               "secrets" => ["SEARCH_KEY"],
               "accounts" => ["mail"],
               "servers" => [],
               "credentials" => [],
               "channels" => [],
               "local" => []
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

      assert {:error, "invalid_request", message} =
               Client.run(context.admin, "packs.install", input)

      assert message =~ "servers: mail_home, mail_work"

      add_server(context, "mail_work", %{"gated" => ["DRAFT_*"]})
      add_server(context, "mail_home", %{"gated" => ["SEND_*"], "except" => ["ADMIN_*"]})

      assert {:ok, %{"agents" => [%{"id" => id}], "saved" => saved}} =
               Client.run(context.admin, "packs.install", input)

      assert %{"operation" => "servers.put", "name" => "mail_work"} in saved
      refute %{"operation" => "servers.put", "name" => "mail_home"} in saved

      assert {:ok, %{"servers" => servers}} =
               Client.run(context.admin, "servers.list", %{"owner" => "payments"})

      settings = Map.new(servers, &{&1["name"], &1["settings"]})
      assert settings["mail_work"]["gated"] == ["DRAFT_*", "SEND_*"]
      assert settings["mail_work"]["except"] == ["ADMIN_*"]
      assert settings["mail_work"]["url"] == "http://127.0.0.1:1/mail_work"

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

    test "holds back in the agent's policy what a server from config.yaml lacks", context do
      input = %{
        "owner" => "payments",
        "files" => @research,
        "secrets" => %{"SEARCH_KEY" => "key-1"},
        "accounts" => %{"mail" => ["search"]}
      }

      assert {:ok, %{"missing" => %{"servers" => []}, "policies" => [policy]}} =
               Client.run(context.admin, "packs.preview", input)

      assert %{"policy" => %{"deny" => %{"search/ADMIN_*" => "The pack leaves this tool out."}}} =
               policy
    end

    test "uses another owner's server and holds back in the policy what it lacks", context do
      input = %{
        "owner" => "payments",
        "files" => @research,
        "secrets" => %{"SEARCH_KEY" => "key-1"},
        "accounts" => %{"mail" => ["mail_team"]}
      }

      add_server(context, "mail_team", %{"gated" => ["DRAFT_*"]}, "deployment")

      assert {:ok, %{"agents" => [%{"id" => id}], "saved" => saved}} =
               Client.run(context.admin, "packs.install", input)

      refute Enum.any?(saved, &(&1["operation"] == "servers.put"))

      assert {:ok, %{"definition" => %{"tools" => ["mail_team/*", "files"]}}} =
               Client.run(context.admin, "agent.definition", %{"agent" => id})

      assert {:ok, %{"policies" => policies}} =
               Client.run(context.admin, "policies.list", %{"owner" => "payments"})

      assert %{"policy" => %{"deny" => deny, "ask" => ask}} =
               Enum.find(policies, &(&1["name"] == "weekly-research"))

      assert Map.keys(deny) == ["mail_team/ADMIN_*"]
      assert Map.keys(ask) == ["mail_team/SEND_*"]

      assert {:ok, %{"servers" => servers}} =
               Client.run(context.admin, "servers.list", %{"owner" => "deployment"})

      assert %{"settings" => %{"gated" => ["DRAFT_*"]} = settings} =
               Enum.find(servers, &(&1["name"] == "mail_team"))

      refute Map.has_key?(settings, "except")
    end

    test "reports a server it can't hold back for, when the agent has no policy of the pack",
         context do
      files =
        Map.update!(
          @research,
          "agents/weekly-research.md",
          &String.replace(&1, "policy: weekly-research\n", "")
        )

      input = %{
        "owner" => "payments",
        "files" => files,
        "secrets" => %{"SEARCH_KEY" => "key-1"},
        "accounts" => %{"mail" => ["search"]}
      }

      assert {:ok, %{"missing" => %{"servers" => [missing]}}} =
               Client.run(context.admin, "packs.preview", input)

      assert missing == "search (config.yaml's mcp.search needs except: ADMIN_*)"
    end

    test "installs a pack with local settings once config.yaml holds them", context do
      files =
        Map.update!(
          @watch,
          "pack.yaml",
          &(&1 <>
              """
              needs:
                local:
                  roles:
                    watcher: {rules: [{verbs: [read], kinds: [agent]}]}
                  bindings:
                    - {org: payments, role: watcher, subjects: [agent:release-watch]}
              """)
        )

      input = %{"owner" => "payments", "files" => files, "answers" => %{"work" => "a shop"}}

      assert {:error, "invalid_request", message} =
               Client.run(context.admin, "packs.install", input)

      assert message =~ "bindings.watcher (payments: agent:release-watch)"
      assert message =~ "`wardrik pack install` adds them"
      refute message =~ "roles.watcher"

      assert {:ok, %{"agents" => []}} =
               Client.run(context.admin, "agents.find", %{"owner" => "payments"})

      Model.answer(context.fake, [Model.text("Trigger set.")])
      input = Map.put(input, "prefix", "mine-")

      assert {:ok,
              %{"agents" => [%{"name" => "mine-release-watch", "id" => id}], "saved" => saved}} =
               Client.run(context.admin, "packs.install", input)

      assert %{"operation" => "policies.put", "name" => "mine-release-watch"} in saved

      assert {:ok, %{"definition" => %{"policy" => "mine-release-watch"}}} =
               Client.run(context.admin, "agent.definition", %{"agent" => id})
    end

    test "says which credentials and channels the pack needs, and saves nothing without them",
         context do
      fixer = %{
        "pack.yaml" => """
        name: fixer
        version: 0.1.0
        needs:
          computers:
            box:
              image: node:24-bookworm
              secrets: [{name: GH_TOKEN, credential: github}]
        """,
        "agents/fixer.md" => """
        ---
        description: Fixes bugs.
        tools: [box]
        notify: {to: ["slack:#eng"], on: [finished]}
        ---
        You fix bugs.
        """
      }

      input = %{"owner" => "payments", "files" => fixer}

      assert {:ok, %{"missing" => missing}} = Client.run(context.admin, "packs.preview", input)
      assert missing["credentials"] == ["github"]
      assert missing["channels"] == ["slack"]

      assert {:error, "invalid_request", message} =
               Client.run(context.admin, "packs.install", input)

      assert message =~ "channels: slack; credentials: github"

      assert {:ok, %{"computers" => []}} =
               Client.run(context.admin, "computers.list", %{"owner" => "payments"})
    end

    test "keeps a policy saved with the same rules, and refuses one with other rules", context do
      input = %{"owner" => "payments", "files" => @watch, "answers" => %{"work" => "a shop"}}

      {:ok, %{"policies" => [%{"policy" => policy}]}} =
        Client.run(context.admin, "packs.preview", input)

      put = %{"owner" => "payments", "name" => "release-watch", "policy" => policy}
      assert {:ok, _saved} = Client.run(context.admin, "policies.put", put)

      assert {:ok, %{"kept" => kept}} = Client.run(context.admin, "packs.install", input)
      assert %{"operation" => "policies.put", "name" => "release-watch"} in kept

      other = %{put | "name" => "other-watch", "policy" => Map.put(policy, "allow", [])}
      assert {:ok, _saved} = Client.run(context.admin, "policies.put", other)
      renamed = Map.put(input, "as", "other-watch")

      assert {:ok, %{"taken" => %{"policies" => ["other-watch"]}}} =
               Client.run(context.admin, "packs.preview", renamed)
    end
  end

  defp add_server(context, name, settings, owner \\ "payments") do
    input =
      Map.merge(settings, %{
        "owner" => owner,
        "name" => name,
        "url" => "http://127.0.0.1:1/#{name}",
        "auth" => %{"none" => %{}}
      })

    {:ok, _added} = Client.run(context.admin, "servers.put", input)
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

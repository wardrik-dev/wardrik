defmodule Wardrik.CorpusTest do
  use ExUnit.Case, async: true

  # What each release stores, kept as the store wrote it in test/corpus/<version>.json. Every
  # later release must read all of it. A release writes its own with:
  #
  #     mix test test/wardrik/corpus_test.exs --only corpus

  alias DurableServer.Meta
  alias DurableServer.StoredState
  alias ReqLLM.Message.ContentPart
  alias Wardrik.Chat.Replies
  alias Wardrik.Credentials.Authorization
  alias Wardrik.EventLog.Activity
  alias Wardrik.EventLog.Checkpoint
  alias Wardrik.EventLog.Cursor
  alias Wardrik.MCP.Server
  alias Wardrik.Notify.OwnedRoom
  alias Wardrik.Notify.OwnedWebhook
  alias Wardrik.Notify.Target
  alias Wardrik.OAuth.Apps
  alias Wardrik.Operations.NotifyTargets
  alias Wardrik.Operations.Policies
  alias Wardrik.Operations.Prices
  alias Wardrik.Operations.Servers
  alias Wardrik.Operations.Suggestions
  alias Wardrik.Operations.Workflows
  alias Wardrik.Policy.Ask
  alias Wardrik.Policy.Spending
  alias Wardrik.Principal
  alias Wardrik.Store.Durable
  alias Wardrik.Store.Format
  alias Wardrik.ToolCall
  alias Wardrik.Vault.Sealed
  alias Wardrik.Workflows.Records
  alias Wardrik.Workflows.Run
  alias Wardrik.Workflows.StepRun
  alias Wardrik.Workspace.File
  alias WardrikCore.Agent.State
  alias WardrikCore.Span

  @corpus Path.expand("../corpus", __DIR__)
  @middleware [{Wardrik.Policy.Middleware, []}]

  @formats %{
    "wardrik_vault" => Sealed,
    "wardrik_workspace" => File,
    "wardrik_owned/providers" => Apps,
    "wardrik_owned/servers" => Servers,
    "wardrik_owned/notify_targets" => NotifyTargets,
    "wardrik_owned/policies" => Policies,
    "wardrik_owned/prices" => Prices,
    "wardrik_owned/workflows" => Workflows,
    "wardrik_owned/suggestions" => Suggestions,
    "wardrik_mcp/servers" => Server,
    "wardrik_mcp/tools" => Format.JSON,
    "wardrik_workflows/runs" => Records,
    "wardrik_workflows/running" => Format.JSON,
    "wardrik_workflows/results" => Format.JSON,
    "wardrik_activity" => Checkpoint,
    "wardrik" => Format.JSON,
    "durable" => Format.JSON,
    "durable/unreadable" => Format.JSON
  }

  test "reads what every release kept" do
    files = Path.join(@corpus, "*.json")

    for file <- Path.wildcard(files),
        row <- rows(file),
        do: read!(row, Path.basename(file))
  end

  test "reads what this release keeps" do
    for row <- keep(), do: read!(row, "this release")
  end

  @tag :corpus
  test "writes this release's corpus" do
    version = Mix.Project.config()[:version]
    Elixir.File.mkdir_p!(@corpus)
    rows = JSON.encode!(keep())
    path = Path.join(@corpus, version <> ".json")
    Elixir.File.write!(path, rows)
  end

  defp rows(file) do
    file
    |> Elixir.File.read!()
    |> JSON.decode!()
  end

  defp raw(store) do
    paths = store.adapter.keys(store.config, "")

    for path <- Enum.sort(paths) do
      {text, _vsn} = store.adapter.lookup(store.config, path)
      %{"path" => path, "text" => text}
    end
  end

  defp read!(%{"path" => path, "text" => text}, release) do
    [scope, key] = String.split(path, ":", parts: 2)

    format =
      Map.get(@formats, scope) || flunk("#{release} keeps #{scope}, which nothing here reads")

    assert {:ok, value} = Format.decode(format, text), "#{release}: #{path}"
    check!(scope, key, value, release)
  end

  defp check!("durable", "wardrik/agents/" <> _key = key, value, release) do
    state =
      value["vsn"]
      |> WardrikCore.Agent.load_state(value["state"])
      |> State.configure(middleware: @middleware)

    assert State.ready?(state), "#{release}: #{key}: #{State.unreadable(state)}"
  end

  defp check!("wardrik", "delegation/asked/" <> _key = key, asker, release),
    do: cursor!(key, asker, release)

  defp check!("wardrik", "delegation/runs/" <> _key = key, %{"asker" => asker}, release),
    do: cursor!(key, asker, release)

  defp check!(_scope, _key, _value, _release), do: :ok

  defp cursor!(key, %{"after" => text}, release),
    do: assert({:ok, _cursor} = Cursor.decode(text), "#{release}: #{key}")

  # One of each kind of value Wardrik keeps, written through the store as it writes them.
  defp keep do
    store = Wardrik.Store.ETS.new(name: :"corpus #{System.unique_integer([:positive])}")
    start_supervised!({Wardrik.Store, store})
    maria = %Principal{id: "acme/@maria", attributes: %{"name" => "Maria"}}

    vault = Wardrik.Store.scope(store, "wardrik_vault", format: Sealed)
    key = :crypto.strong_rand_bytes(32)

    for {path, kind} <- [{"acme/GITHUB", :secret}, {"acme%2F%40maria/github", :grant}] do
      sealed = Sealed.seal("value", key: key, path: path, kind: kind)
      {:ok, _vsn} = Wardrik.Store.put(vault, path, sealed)
    end

    file = %File{
      content: "Notes.",
      by: "agt_1",
      at: ~U[2026-11-13 12:00:00Z],
      labels: ["outside"]
    }

    {:ok, _version} =
      Wardrik.Workspace.Files.write(store,
        tree: "agents/agt_1",
        path: "notes.md",
        file: file,
        version: nil
      )

    put_owned_app(%{store: store})
    mcp(store)
    agents(store, maria)
    activity(store)
    delegation(store)
    workflows(store, maria)

    raw(store)
  end

  defp put_owned_app(wardrik) do
    app = %{
      owner: "acme",
      name: "linear",
      id: "abc",
      secret: "LINEAR_SECRET",
      opts: [
        issuer: "https://linear.app",
        client_id: "client",
        scopes: ["read"],
        client_auth: :basic,
        flow: :device,
        authorization_params: %{"prompt" => "consent"}
      ]
    }

    server = %{
      owner: "acme",
      name: "crm",
      url: "https://crm.test/mcp",
      auth: "oauth",
      provider: nil,
      credential: "acme:server:crm",
      settings: %{"url" => "https://crm.test/mcp", "auth" => %{"oauth" => %{}}}
    }

    webhook = {OwnedWebhook, url: "https://hooks.test/ops", owner: "acme", secret: "SIGNING"}
    room = {OwnedRoom, channel: "slack", room: "#ops", owner: "acme"}

    policy = %{owner: "acme", name: "coding", fields: %{"ask" => ["shell/*"]}}

    :ok = Wardrik.Owned.put(wardrik, Apps, app)
    :ok = Wardrik.Owned.put(wardrik, Servers, server)

    for {name, target} <- [{"ops", webhook}, {"updates", room}],
        do:
          :ok =
            Wardrik.Owned.put(wardrik, NotifyTargets, %Target{
              owner: "acme",
              name: name,
              sender: target
            })

    :ok = Wardrik.Owned.put(wardrik, Policies, policy)

    price = %{
      owner: "deployment",
      name: "zai_coding_plan:glm-5.1",
      price: %{"priced_as" => "zai:glm-5.1", "markup" => 0.1}
    }

    :ok = Wardrik.Owned.put(wardrik, Prices, price)

    workflow = %{
      owner: "acme",
      name: "fix-issue",
      saved_by: "acme/@maria",
      workflow: %{
        "name" => "fix-issue",
        "jobs" => %{"test" => %{"runs-on" => "box", "steps" => [%{"run" => "mix test"}]}}
      }
    }

    :ok = Wardrik.Owned.put(wardrik, Workflows, workflow)

    suggestion = %{
      owner: "acme/@maria",
      name: "file-invoices",
      made_by: "acme/@maria/inbox",
      title: "File supplier invoices to Drive.",
      reason: "38 of 96 emails this week were supplier invoices.",
      steps: [%{"operation" => "workflows.put", "input" => %{"owner" => "me", "name" => "file"}}],
      status: :declined,
      note: "My accountant does this.",
      made_at: ~U[2026-12-23 09:00:00Z],
      decided_at: ~U[2026-12-23 10:00:00Z],
      decided_by: "acme/@maria"
    }

    :ok = Wardrik.Owned.put(wardrik, Suggestions, suggestion)
  end

  defp workflows(store, maria) do
    fields = %{
      "name" => "fix",
      "on" => %{"workflow_dispatch" => %{"inputs" => %{"issue" => %{"required" => true}}}},
      "jobs" => %{
        "test" => %{
          "runs-on" => "box",
          "outputs" => %{"result" => "${{ steps.check.outputs.result }}"},
          "steps" => [%{"id" => "check", "run" => "mix test"}]
        },
        "review" => %{
          "needs" => "test",
          "strategy" => %{"matrix" => %{"area" => ["security", "style"]}},
          "steps" => [
            %{
              "agent" => "acme/reviewer",
              "prompt" => "Review ${{ matrix.area }} of ${{ inputs.issue }}."
            }
          ]
        }
      }
    }

    {:ok, workflow} = Wardrik.Workflow.decode(fields)
    at = ~U[2026-12-22 12:00:00Z]

    step = %StepRun{
      id: "check",
      name: "check",
      outcome: :success,
      conclusion: :success,
      outputs: %{"result" => "ok"},
      summary: "All tests passed.",
      log: "ok\n"
    }

    run =
      "wfr_1"
      |> Run.new(
        title: workflow.name,
        workflow: workflow,
        source: fields,
        owner: "acme",
        principal: maria,
        inputs: %{"issue" => "42"},
        event: %{"action" => "opened"},
        trigger: "webhook",
        at: at
      )
      |> Run.start_job("test", at)
      |> Run.add_step("test", step)

    ended =
      run
      |> Run.end_job("test", {:success, %{"result" => "ok"}}, at)
      |> Run.start_matrix("review", [%{"area" => "security"}, %{"area" => "style"}], at)
      |> Run.start_instance("review", 0, at)
      |> Run.add_instance_step("review", 0, %{step | id: "step-1", outputs: %{"text" => "Fine."}})

    :ok = Records.put(%{store: store}, run)
    sent = %{"code" => %{"from" => "review", "feedback" => "Add a test.", "iteration" => 2}}
    :ok = Records.put(%{store: store}, %{ended | id: "wfr_2", sent_back: sent})
    :ok = Records.put_result(%{store: store}, "wfr_2/review/1/0", %{"verdict" => "approve"})
  end

  defp activity(store) do
    checkpoints = Wardrik.Store.scope(store, "wardrik_activity", format: Checkpoint)
    log = {"acme/triage", "C1"}
    traceparent = "00-4bf92f3577b34da6a3ce929d0e0e4736-00f067aa0ba902b7-01"

    created = %{
      "type" => "wardrik.message.created",
      "time" => "2026-12-27T10:00:00.000000Z",
      "data" => %{"message" => %{"id" => "msg_2"}}
    }

    started = %{
      "type" => "wardrik.tool_call.started",
      "time" => "2026-12-27T10:00:01.000000Z",
      "traceparent" => traceparent,
      "data" => %{"tool" => %{"name" => "books__pay", "call" => %{"id" => "c1"}}}
    }

    initial = Activity.init(since: ~U[2026-12-27 09:00:00Z])
    activity = Enum.reduce([created, started], initial, &Activity.handle_event/2)

    :ok = Checkpoint.save(checkpoints, log, before: Checkpoint.new(), current: {100, activity})
  end

  defp delegation(store) do
    delegation = Wardrik.Store.scope(store, "wardrik")
    asked_after = Cursor.encode(%{{"acme/reconciler", nil} => 41})
    asker = %{"agent" => "acme/triage", "conversation" => "C1", "after" => asked_after}
    {:ok, _vsn} = Wardrik.Store.put(delegation, "delegation/asked/acme%2Freconciler/msg_1", asker)
    runs = %{"asker" => asker, "message" => "msg_2"}
    {:ok, _vsn} = Wardrik.Store.put(delegation, "delegation/runs/acme%2Freconciler/run_1", runs)
  end

  defp mcp(store) do
    mcp = Wardrik.Store.scope(store, "wardrik_mcp")

    opts = [
      transport:
        {:streamable_http,
         url: "https://crm.test/mcp",
         headers: %{"authorization" => ["Bearer ", {:secret, "CRM_KEY"}]}},
      prefix: "crm",
      owner: "acme",
      only: ["search"],
      gated: ["create_*"],
      cost: [usd: 0.001]
    ]

    servers = Wardrik.Store.scope(mcp, "servers", format: Server)
    {:ok, _vsn} = Wardrik.Store.put(servers, "acme:crm", opts)

    tools = [
      %{"name" => "search", "description" => "Search.", "inputSchema" => %{"type" => "object"}}
    ]

    listed = Wardrik.Store.scope(mcp, "tools")
    {:ok, _vsn} = Wardrik.Store.put(listed, "acme:crm", tools)
  end

  defp agents(store, maria) do
    {:ok, %{state: backend}} = Durable.init_backend(store: store)
    context = Wardrik.Context.new(agent_id: "acme/triage", middleware: @middleware)
    span = Span.root()

    messages = [
      ReqLLM.Context.user("Pay the bill.", %{
        id: "msg_1",
        sent_at: ~U[2026-11-13 12:00:00Z],
        principal: maria,
        labels: ["outside"]
      }),
      %ReqLLM.Message{
        role: :assistant,
        content: [
          %ContentPart{type: :thinking, text: "Check first.", metadata: %{signature: "sig=="}},
          %ContentPart{type: :text, text: "Paying."},
          %ContentPart{type: :image, data: <<137, 80, 78, 71>>, media_type: "image/png"}
        ],
        tool_calls: [ReqLLM.ToolCall.new("c1", "books__pay", ~s({"amount":1200}))],
        reasoning_details: [
          %ReqLLM.Message.ReasoningDetails{
            text: "Check first.",
            signature: "s",
            provider: :anthropic
          }
        ]
      }
    ]

    parked = %{
      at: ~U[2026-11-13 12:00:00.000000Z],
      reason:
        {:tool_calls,
         [
           {%ToolCall{id: "c1", name: "books__pay", arguments: %{"amount" => 1200}},
            {:park, %Ask{interrupt: "tool_approval", message: "Pay $1,200?", labels: ["outside"]}}},
           {%ToolCall{id: "c2", name: "github__list"},
            {:park, Authorization.new("github", "https://x.test/1", maria)}},
           {%ToolCall{id: "c3", name: "mail__send"}, {:park, :in_doubt}},
           {%ToolCall{id: "c4", name: "echo"}, {:ok, %{"said" => "done"}}},
           {%ToolCall{id: "c5", name: "fail"}, {:error, "It failed."}}
         ]},
      history: 1,
      added: Enum.drop(messages, 1),
      metadata: %{},
      span: span,
      measurements: %{usd: 0.01, input_tokens: 120}
    }

    spent = %{
      0 => %{
        period: {:day, ~D[2026-11-13]},
        usd: 1.5,
        tokens: 300,
        granted: %{usd: 5},
        unpriced: false
      }
    }

    waiting = %{
      State.new(agent_id: "acme/triage", model: "anthropic:claude-haiku-4-5", context: context)
      | state: :waiting,
        parked: parked,
        messages: messages
    }

    waiting =
      put_in(waiting, [Access.key(:context), Access.key(:private)], %{
        Spending.Spent => spent,
        Spending.Counted => %{trace: span.trace, counted: %{usd: 0.01}}
      })

    due = %{
      waiting
      | agent_id: "acme/drafts",
        state: :running,
        parked: nil,
        checkpoint: %{
          history: 0,
          added: messages,
          calls: [
            %ToolCall{id: "c1", name: "books__pay", arguments: %{}},
            %ToolCall{id: "c2", name: "books__pay", arguments: %{}}
          ],
          results: %{"c1" => {:ok, "paid"}, "c2" => {:park, :in_doubt}},
          rounds: 24,
          metadata: %{},
          private: %{},
          span: span,
          measurements: %{}
        }
    }

    asked = %{
      waiting
      | agent_id: "acme/budget",
        parked: %{parked | reason: %Ask{interrupt: "model_approval", message: "Over budget."}}
    }

    for state <- [waiting, due, asked] do
      stored = %StoredState{vsn: 2, state: State.dump(state), meta: %Meta{}}
      key = "wardrik/agents/" <> URI.encode_www_form(state.agent_id)
      {:ok, _put} = Durable.put_object(backend, key, stored, [])
    end

    room = %{
      Replies.State.new("T1", "C1")
      | cursor: "c-1",
        conversations: [{"acme/triage", "C1"}],
        senders: %{"msg_1" => "U1"},
        askers: %{"msg_2" => "U2"},
        runs: %{
          {"acme/triage", "C1"} => %{
            id: "run_1",
            answering: ["msg_1"],
            asked_by: "U1",
            asker: "U1",
            progress: "1696.5678",
            prompts: ["Send it"],
            steps: [
              %Wardrik.Chat.Step{
                id: "msg_3",
                title: "Thinking",
                status: :running,
                details: "Checking the calendar.",
                shown: 9,
                since: ~U[2026-11-25 10:00:00Z]
              }
            ]
          }
        }
    }

    stored = %StoredState{vsn: 4, state: Replies.State.dump(room), meta: %Meta{}}
    {:ok, _put} = Durable.put_object(backend, "wardrik/replies/T1/C1", stored, [])
  end
end

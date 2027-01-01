defmodule WardrikWeb.Test.Server do
  @moduledoc "A `Wardrik.Server` that answers from fixed data and records what it was asked."
  @behaviour Wardrik.Server

  alias Wardrik.Server.Request

  @agents [
    %{
      "id" => "triage",
      "status" => "parked",
      "pending" => 1,
      "spent_today" => %{"usd" => 0.25, "tokens" => 900},
      "node" => "a@host"
    },
    %{
      "id" => "digest",
      "status" => "idle",
      "pending" => 0,
      "spent_today" => %{"usd" => 0, "tokens" => 0},
      "node" => "a@host"
    }
  ]

  @interrupt %{
    "id" => "toolu_1",
    "name" => "github__open_issue",
    "message" => "Open an issue?",
    "reason" => "tool_approval",
    "arguments" => %{"title" => "Flaky"}
  }

  @runtime %{
    "nodes" => [
      %{
        "name" => "wardrik@box1",
        "agents" => 12,
        "uptime_ms" => 86_400_000,
        "otp_release" => "28",
        "erts_version" => "16.1.2",
        "elixir_version" => "1.20.2",
        "architecture" => "x86_64-pc-linux-gnu",
        "logical_processors" => 8,
        "schedulers" => 8,
        "schedulers_online" => 8,
        "dirty_cpu_schedulers" => 8,
        "dirty_io_schedulers" => 10,
        "scheduler_utilization" => 0.12,
        "run_queue" => 0,
        "memory" => %{
          "total" => 98_566_144,
          "processes" => 31_457_280,
          "processes_used" => 31_195_136,
          "system" => 67_108_864,
          "atom" => 1_056_768,
          "atom_used" => 1_040_384,
          "binary" => 4_194_304,
          "code" => 25_165_824,
          "ets" => 5_242_880,
          "persistent_term" => 1_048_576,
          "resident" => 163_577_856
        },
        "process_groups" => [
          %{
            "module" => "ThousandIsland.Acceptor",
            "application" => "thousand_island",
            "processes" => 100,
            "memory_bytes" => 2_867_200
          },
          %{
            "module" => "WardrikCore.Agent",
            "application" => "wardrik_core",
            "processes" => 12,
            "memory_bytes" => 1_572_864
          },
          %{"module" => ":erlang", "processes" => 3, "memory_bytes" => 30_000}
        ],
        "processes" => %{"count" => 1203, "limit" => 1_048_576},
        "ports" => %{"count" => 42, "limit" => 65_536},
        "atoms" => %{"count" => 61_000, "limit" => 1_048_576},
        "ets_tables" => %{"count" => 180, "limit" => 8192},
        "reductions" => 912_000_000,
        "garbage_collections" => %{"count" => 420_000, "words_reclaimed" => 2_100_000_000},
        "io" => %{"input_bytes" => 52_428_800, "output_bytes" => 31_457_280},
        "context_switches" => 31_000_000,
        "connected_nodes" => ["wardrik@box2"],
        "os" => %{
          "load_1" => 0.42,
          "load_5" => 0.38,
          "load_15" => 0.3,
          "memory_total_bytes" => 16_777_216_000,
          "memory_available_bytes" => 9_663_676_416,
          "disks" => [
            %{"path" => "/", "total_bytes" => 256_000_000_000, "used_percent" => 41},
            %{"path" => "/dev/shm", "total_bytes" => 505_778_176, "used_percent" => 0},
            %{"path" => "/data", "total_bytes" => 1_021_005_824, "used_percent" => 100}
          ]
        }
      }
    ],
    "agents" => [
      %{
        "agent" => "triage",
        "node" => "wardrik@box1",
        "memory_bytes" => 1_843_200,
        "binary_bytes" => 524_288,
        "processes" => 3,
        "message_queue" => 0,
        "reductions" => 4_810_233
      }
    ]
  }

  def list_asks, do: for({id, input} <- list_requests(), do: {id, input})
  def list_streams, do: for({:stream, id, input} <- list_requests(), do: {id, input})
  defp list_requests, do: Agent.get(__MODULE__, &Enum.reverse/1)
  def start, do: Agent.start_link(fn -> [] end, name: __MODULE__)

  @doc "Sets the items of the assistant's conversation, which `agent.timeline` answers."
  def put_assistant_items(items),
    do: Agent.update(__MODULE__, &[{:assistant, :items, items} | &1])

  defp fill_audit(count) do
    for number <- 1..count do
      %{
        "id" => "fill#{number}",
        "type" => "wardrik.agent.defined",
        "time" => "2026-11-10T16:00:00Z",
        "data" => %{"agent" => %{"id" => "triage"}, "actor" => %{"id" => "acme/@ana"}}
      }
    end
  end

  defp name_chat(id, title) do
    list_threads()
    |> hd()
    |> Map.merge(%{"agent" => "busy", "id" => id, "title" => title})
  end

  defp list_assistant_items do
    Agent.get(
      __MODULE__,
      &Enum.find_value(&1, [], fn
        {:assistant, :items, items} -> items
        _request -> nil
      end)
    )
  end

  @impl true
  def run(%Request{operation: id, input: input}) do
    Agent.update(__MODULE__, &[{id, input} | &1])
    reply(id, input)
  end

  defp reply("agents.list", %{"agents" => ids}) do
    {:ok, %{"agents" => entries}} = reply("agents.list", %{})
    {:ok, %{"agents" => Enum.filter(entries, &(&1["id"] in ids))}}
  end

  defp reply("agents.list", _input) do
    [triage, digest] = @agents
    {:ok, %{"agents" => [triage, Map.put(digest, "conversations", 12)]}}
  end

  defp reply("conversations.list", %{"agent" => "busy", "after" => "after-newest"}),
    do: {:ok, %{"conversations" => [name_chat("C2", "Oldest chat")], "next" => nil}}

  defp reply("conversations.list", %{"agent" => "busy"}),
    do: {:ok, %{"conversations" => [name_chat("C1", "Newest chat")], "next" => "after-newest"}}

  defp reply("conversations.list", %{"agent" => "triage"}) do
    [thread | _older] = list_threads()

    running =
      Map.merge(thread, %{
        "agent" => "triage",
        "id" => "C1",
        "title" => "Release 1.2 is out",
        "status" => "running"
      })

    {:ok, %{"conversations" => [running], "next" => nil}}
  end

  defp reply("conversations.list", input) do
    listed =
      Enum.filter(list_threads(), fn thread ->
        Map.get(input, "agent", "digest") == thread["agent"] and
          Map.get(input, "sender", "ana") == thread["sender"]["id"] and
          String.contains?(thread["title"], Map.get(input, "query", ""))
      end)

    {:ok, %{"conversations" => listed, "next" => nil}}
  end

  defp reply("interrupts.list", input) do
    waiting = [
      %{
        "agent" => %{"id" => "triage"},
        "interrupt" => @interrupt,
        "run" => "r1",
        "since" => "2026-10-22T09:00:00Z",
        "asked" => "ana"
      }
    ]

    {:ok,
     %{
       "interrupts" =>
         Enum.filter(waiting, &(&1["agent"]["id"] in Map.get(input, "agents", ["triage"])))
     }}
  end

  # A web chat no one has written in yet.
  defp reply("agent.read", %{"conversation" => "conv_" <> _new}),
    do: {:error, Wardrik.Error.new(:not_found, "There's no such conversation.")}

  defp reply("agent.read", %{"agent" => "triage"}) do
    agent = hd(@agents)

    {:ok,
     Map.merge(agent, %{
       "cursor" => "c1",
       "interrupts" => [@interrupt],
       "activity" => %{
         "since" => "2026-11-10T18:00:00Z",
         "doing" => [
           %{"type" => "wardrik.tool_call.started", "tool" => %{"name" => "github__search"}}
         ]
       }
     })}
  end

  defp reply("agent.runs", %{"agent" => "busy"}) do
    {:ok, %{"runs" => [run | _older], "totals" => totals}} = reply("agent.runs", %{})
    runs = for number <- 1..150, do: %{run | "id" => "n#{number}"}
    {:ok, %{"runs" => runs, "totals" => %{totals | "runs" => 150}}}
  end

  defp reply("agent.runs", _input),
    do:
      {:ok,
       %{
         "runs" => [
           %{
             "id" => "r1",
             "status" => "completed",
             "model" => "zai:glm",
             "source" => "message",
             "started_at" => "2026-11-10T18:00:00Z",
             "duration_ms" => 4200,
             "input_tokens" => 8400,
             "output_tokens" => 1200,
             "cost_micro_usd" => 1200,
             "tool_calls" => 2,
             "tool_errors" => 1
           },
           %{
             "id" => "r2",
             "conversation" => "C1",
             "triggers" => ["sweep"],
             "status" => "failed",
             "started_at" => "2026-11-10T17:00:00Z",
             "error" => "The model timed out.",
             "input_tokens" => 0,
             "output_tokens" => 0,
             "cost_micro_usd" => 0,
             "tool_calls" => 0,
             "tool_errors" => 0
           }
         ],
         "totals" => %{
           "runs" => 2,
           "failed" => 1,
           "input_tokens" => 8400,
           "output_tokens" => 1_200_000,
           "cost_micro_usd" => 1200,
           "tool_calls" => 2,
           "last_at" => "2026-11-10T18:00:00Z"
         }
       }}

  defp reply("agent.calls", _input),
    do:
      {:ok,
       %{
         "calls" => [
           %{"id" => "toolu_2", "name" => "github__search", "elapsed_ms" => 900, "run" => "r1"}
         ]
       }}

  defp reply("events.head", _input), do: {:ok, %{"cursor" => "c0"}}

  defp reply("events.list", %{"order" => "newest", "before" => "before-e8"}),
    do: {:ok, %{"events" => [], "next" => "before-e8"}}

  defp reply("events.list", %{"agents" => [agent], "order" => "newest", "before" => "before-e9"}),
    do:
      {:ok,
       %{
         "events" => [
           %{
             "id" => "e8",
             "type" => "wardrik.run.started",
             "time" => "2026-11-10T18:30:00Z",
             "agent" => agent,
             "data" => %{}
           }
         ],
         "next" => "before-e8"
       }}

  defp reply("events.list", %{"agents" => [agent], "order" => "newest"}),
    do:
      {:ok,
       %{
         "events" => [
           %{
             "id" => "e9",
             "type" => "wardrik.run.started",
             "time" => "2026-11-10T19:00:00Z",
             "agent" => agent,
             "conversation" => "C1",
             "traceparent" => "00-0af7651916cd43dd8448eb211c80319c-b7ad6b7169203331-01",
             "data" => %{"model" => "zai:glm"}
           }
         ],
         "next" => "before-e9"
       }}

  defp reply("agent.events", _input),
    do:
      {:ok,
       %{
         "events" => [
           %{
             "id" => "e1",
             "type" => "wardrik.run.started",
             "time" => "2026-11-10T18:00:00Z",
             "agent" => "triage",
             "traceparent" => "00-0af7651916cd43dd8448eb211c80319c-b7ad6b7169203331-01",
             "data" => %{"model" => "zai:glm"}
           }
         ],
         "next" => "before-e1"
       }}

  defp reply("deployment.reload", _input),
    do: {:ok, %{"reloaded" => 2, "problems" => []}}

  defp reply("deployment.runtime", _input), do: {:ok, @runtime}

  defp reply("agent.resolved", %{"agent" => "triage"}),
    do:
      {:ok,
       %{
         "agent" => "triage",
         "principal" => %{"id" => "user_42"},
         "servers" => [
           %{
             "name" => "github",
             "server" => "acme:github",
             "owner" => "acme",
             "tools" => ["github__search"]
           },
           %{"name" => "linear", "server" => "acme:linear", "tools" => []}
         ],
         "policy" => [%{"deny" => ["shell/*"]}, %{}],
         "policies" => %{"careful" => %{"ask" => ["echo"]}},
         "defaults" => %{"model" => "zai:glm"},
         "notify" => [%{"name" => "ops", "target" => "ops"}, %{"name" => "pager"}],
         "channels" => %{"slack" => "T0123"},
         "workspaces" => %{"runbooks" => "read"},
         "knowledge" => ["acme"]
       }}

  defp reply("agent.runtime", %{"agent" => "triage"}),
    do: {:ok, hd(@runtime["agents"])}

  defp reply("agent.read", %{"agent" => "busy"}), do: reply("agent.read", %{"agent" => "digest"})

  defp reply("agent.read", %{"agent" => "digest"}) do
    digest =
      @agents
      |> List.last()
      |> Map.merge(%{
        "cursor" => "c1",
        "interrupts" => [],
        "activity" => %{"since" => "2026-11-10T18:00:00Z", "doing" => []}
      })

    {:ok, digest}
  end

  defp reply("agent.read", _input),
    do: {:error, Wardrik.Error.new(:not_found, "There's no such agent.")}

  defp reply("agent.timeline", %{"conversation" => "secret " <> owner}) do
    secret = %{"name" => "DEVTO_API_KEY", "purpose" => "api_key", "owner" => owner}

    step = %{
      "type" => "tool",
      "name" => "secret_request",
      "status" => "ok",
      "arguments" => Map.delete(secret, "owner"),
      "result" => %{"secret" => secret, "url" => "https://example.com/web/secrets"}
    }

    run = %{"id" => "r1", "kind" => "run", "status" => "completed", "steps" => [step]}
    {:ok, %{"items" => [run], "more" => false}}
  end

  defp reply("agent.timeline", %{"conversation" => "sign-in" <> _person}),
    do:
      {:ok,
       %{
         "cursor" => "c1",
         "more" => false,
         "items" => [
           %{"id" => "m1", "kind" => "user", "text" => "Email Ana the notes", "sender" => "ana"},
           %{
             "id" => "r1",
             "kind" => "run",
             "status" => "waiting",
             "steps" => [],
             "interrupts" => [
               %{
                 "id" => "toolu_9",
                 "reason" => "authorization",
                 "message" => "Sign in to team-gmail at https://example.com/connect.",
                 "name" => "gmail__send_email",
                 "arguments" => %{"to" => "ana@example.com"}
               }
             ]
           }
         ]
       }}

  defp reply("agent.authorization", %{"conversation" => "sign-in other"}),
    do: {:error, Wardrik.Error.new(:forbidden, "Only the person who signs in can see the link.")}

  defp reply("agent.authorization", %{"interrupt" => "toolu_9"}),
    do: {:ok, %{"url" => "https://example.com/connect/gmail"}}

  defp reply("agent.timeline", %{"through" => "run-r1", "limit" => 1}),
    do:
      {:ok,
       %{
         "cursor" => "c1",
         "more" => true,
         "items" => [
           %{
             "id" => "run-r1",
             "kind" => "run",
             "status" => "completed",
             "model" => "zai:glm",
             "cost_micro_usd" => 1200,
             "steps" => [%{"id" => "s1", "type" => "text", "text" => "Filed the flaky test."}]
           }
         ]
       }}

  defp reply("agent.timeline", %{"through" => _gone}),
    do: {:ok, %{"cursor" => "c1", "more" => false, "items" => []}}

  defp reply("agent.timeline", %{"before" => "m1"}),
    do:
      {:ok,
       %{
         "cursor" => "c1",
         "more" => false,
         "items" => [%{"id" => "m0", "kind" => "user", "text" => "Morning", "sender" => "ana"}]
       }}

  defp reply("agent.timeline", %{"agent" => "assistant"}),
    do: {:ok, %{"cursor" => "c1", "more" => false, "items" => list_assistant_items()}}

  defp reply("agent.timeline", _input),
    do:
      {:ok,
       %{
         "cursor" => "c1",
         "more" => true,
         "items" => [
           %{
             "id" => "m1",
             "kind" => "user",
             "text" => "File the flaky test",
             "sender" => "ana",
             "at" => "2026-11-10T18:00:00Z"
           },
           %{
             "id" => "r1",
             "kind" => "run",
             "status" => "waiting",
             "model" => "zai:glm",
             "cost_micro_usd" => 1200,
             "started_at" => "2026-11-10T18:00:05Z",
             "steps" => [
               %{
                 "id" => "s1",
                 "type" => "text",
                 "text" => "Opening an issue.\n\n| Test | Fails |\n| --- | --- |\n| sync | 3 |",
                 "live" => false
               },
               %{
                 "id" => "s2",
                 "type" => "tool",
                 "name" => "github__search",
                 "status" => "error",
                 "error" => "Rate limited.",
                 "arguments" => %{"q" => "flaky"},
                 "result" => nil
               },
               %{
                 "id" => "s2b",
                 "type" => "tool",
                 "name" => "server_save",
                 "status" => "ok",
                 "error" => nil,
                 "arguments" => %{"name" => "trading"},
                 "result" => %{
                   "server" => "trading",
                   "connected" => false,
                   "authorization" => %{
                     "url" => "https://auth.test/authorize?state=s",
                     "code" => "WXYZ-1234"
                   }
                 }
               },
               %{
                 "id" => "s3",
                 "type" => "subagent",
                 "name" => "research",
                 "status" => "ok",
                 "tools" => 3,
                 "answer" => "Found two reports."
               },
               %{
                 "id" => "decision-toolu_0",
                 "type" => "decision",
                 "decision" => "approved",
                 "name" => "github__search",
                 "by" => %{"id" => "user_ana", "name" => "Ana"},
                 "note" => "Only open issues.",
                 "reason" => nil
               },
               %{
                 "id" => "decision-budget",
                 "type" => "decision",
                 "decision" => "expired",
                 "name" => nil,
                 "by" => nil,
                 "note" => nil,
                 "reason" => "Nobody answered within an hour."
               }
             ],
             "interrupts" => [@interrupt]
           }
         ]
       }}

  defp reply(decision, %{"note" => "fail"}) when decision in ["agent.approve", "agent.deny"],
    do: {:error, Wardrik.Error.new(:conflict, "The agent waits on nothing.")}

  defp reply("suggestions.list", %{"owner" => "me", "status" => "open"}) do
    suggestion = %{
      "owner" => "acme/@ana",
      "name" => "invoice-total",
      "made_by" => "triage",
      "title" => "Total your invoices each week.",
      "reason" => "38 of the 96 emails I sorted were invoices.",
      "steps" => [%{"operation" => "workflows.put", "input" => %{"name" => "invoice-total"}}],
      "status" => "open",
      "made_at" => "2026-12-23T09:00:00Z"
    }

    {:ok, %{"suggestions" => [suggestion]}}
  end

  defp reply("suggestions.accept", %{"name" => "invoice-total"}),
    do: {:ok, %{"status" => "accepted"}}

  defp reply("suggestions.decline", %{"name" => "invoice-total"}),
    do: {:ok, %{"status" => "declined"}}

  defp reply("agent.approve", _input),
    do: {:ok, %{"decisions" => [%{"id" => "toolu_1", "decision" => "approved"}]}}

  defp reply("agent.deny", _input),
    do: {:ok, %{"decisions" => [%{"id" => "toolu_1", "decision" => "rejected"}]}}

  defp reply("agent.ask", %{"content" => "fail"}),
    do: {:error, Wardrik.Error.new(:unavailable, "The agent is too busy to confirm the message.")}

  defp reply("agent.ask", _input), do: {:ok, %{"message" => %{"id" => "m2", "cursor" => "c2"}}}

  @files %{
    "notes/launch.md" =>
      "---\nkind: plan\n---\n# Launch\n\n- [x] Draft\n\nSee [the log](../log.txt) and [docs](https://wardrik.tech).\n\n<script>alert(1)</script>\n",
    "log.txt" => "# not a heading",
    "data.json" => "{\"a\": 1}",
    "AGENTS.md" => "Conventions of triage"
  }

  @written %{
    "log.txt" => "2026-11-12T09:00:00Z",
    "data.json" => "2026-11-11T09:00:00.250Z"
  }

  defp reply("agent.files", _input) do
    files = for {path, content} <- @files, do: describe_file(path, content)
    {:ok, %{"files" => files}}
  end

  defp reply("agent.file", %{"path" => path}) when is_map_key(@files, path) do
    content = @files[path]
    {:ok, %{"file" => describe_file(path, content), "content" => content}}
  end

  defp reply("agent.file", %{"path" => path}),
    do: {:error, Wardrik.Error.new(:not_found, "triage has no file #{path}.")}

  defp reply("agent.file_put", %{"content" => "late"}),
    do: {:error, Wardrik.Error.new(:conflict, "It changed since it was read.")}

  defp reply("agent.file_put", %{"path" => path, "content" => content}),
    do: {:ok, describe_file(path, content)}

  defp reply("agent.file_delete", _input), do: {:ok, nil}

  defp reply("agent.memory_search", %{"query" => "nothing"}), do: {:ok, %{"hits" => []}}

  defp reply("agent.memory_search", _input) do
    hit = %{"path" => "log.txt", "line" => 1, "excerpt" => "Posted the launch.", "score" => 2.1}
    {:ok, %{"hits" => [hit]}}
  end

  defp reply("knowledge.list", %{"owner" => owner}),
    do: {:ok, %{"files" => [describe_file("AGENTS.md", "Conventions of #{owner}")]}}

  defp reply("knowledge.search", %{"owner" => owner}) do
    hit = %{"path" => "deploys.md", "line" => 3, "excerpt" => "#{owner} deploys on Tuesdays."}
    {:ok, %{"hits" => [hit]}}
  end

  defp reply("knowledge.read", %{"owner" => owner, "path" => "AGENTS.md"}) do
    content = "Conventions of #{owner}"
    {:ok, %{"file" => describe_file("AGENTS.md", content), "content" => content}}
  end

  defp reply("knowledge.put", %{"path" => path, "content" => content}),
    do: {:ok, describe_file(path, content)}

  defp reply("deployment.nodes", _input),
    do:
      {:ok,
       %{
         "nodes" => [%{"name" => "a@host", "agents" => 6}, %{"name" => "b@host", "agents" => 0}],
         "running" => 1,
         "idle" => 4,
         "parked" => 1,
         "asleep" => 3
       }}

  defp reply("agent.definition", input),
    do:
      {:ok,
       %{
         "source" => if(input["agent"] == "filed", do: "config", else: "runtime"),
         "definition" => %{
           "model" => "zai:glm",
           "instructions" => "Triage issues.",
           "tools" => ["github/*"],
           "triggers" => read_triggers(input["agent"])
         },
         "missing" => [],
         "next_runs" => %{"sweep" => "2026-11-10T19:00:00Z"}
       }}

  defp reply(id, input)
       when id in ~w(agent.define agent.trigger_set agent.trigger_remove agent.trigger_pause
                     agent.trigger_resume agent.forget agent.move agent.cancel agent.stop
                     agent.clear agent.spawn agent.kill),
       do: {:ok, input}

  defp reply("audit.list", %{"ending_before" => 1} = input) do
    {:ok, %{"events" => [newest | _older]}} =
      reply("audit.list", Map.delete(input, "ending_before"))

    {:ok, %{"events" => [%{newest | "id" => "oldest"}], "next" => 0}}
  end

  defp reply("audit.list", _input),
    do:
      {:ok,
       %{
         "events" => [
           %{
             "id" => "a1",
             "type" => "wardrik.agent.defined",
             "time" => "2026-11-10T18:00:00Z",
             "data" => %{"agent" => %{"id" => "triage"}, "actor" => %{"id" => "acme/@ana"}}
           },
           %{
             "id" => "a0",
             "type" => "wardrik.interrupt.decided",
             "time" => "2026-11-10T17:00:00Z",
             "data" => %{
               "agent" => %{"id" => "triage"},
               "interrupt" => %{"id" => "call_1"},
               "decision" => "rejected",
               "actor" => %{"id" => "acme/@ana"},
               "assumed_by" => [%{"id" => "app:tok_1"}]
             }
           }
           | fill_audit(98)
         ],
         "next" => 1
       }}

  defp reply("policies.list", %{"owner" => "deployment"}) do
    triage = %{"id" => "triage", "name" => "Triage desk"}

    {:ok,
     %{
       "policies" => [
         %{
           "owner" => "deployment",
           "name" => "careful",
           "source" => "config",
           "policy" => %{"deny" => ["shell/*"], "ask" => %{"echo" => "Echo?"}},
           "agents" => [triage]
         }
       ]
     }}
  end

  defp reply("policies.list", %{"owner" => owner}) do
    coding = %{"ask" => ["shell/*"]}

    {:ok,
     %{
       "policies" => [
         %{
           "owner" => owner,
           "name" => "coding",
           "source" => "runtime",
           "policy" => coding,
           "agents" => []
         }
       ]
     }}
  end

  defp reply("policies.check", %{"name" => "careful"}),
    do: {:ok, %{"valid" => false, "problem" => "careful comes from the configuration."}}

  defp reply("policies.check", %{"policy" => %{"ask" => ask}}) when is_binary(ask),
    do: {:ok, %{"valid" => false, "problem" => "The policy doesn't read: ask takes a list."}}

  defp reply("policies.check", _input), do: {:ok, %{"valid" => true}}

  defp reply("policies.put", %{"owner" => owner, "name" => name, "policy" => policy}) do
    entry = %{"owner" => owner, "name" => name, "source" => "runtime", "policy" => policy}
    {:ok, Map.put(entry, "agents", [])}
  end

  defp reply("policies.remove", %{"owner" => owner, "name" => name}) do
    entry = %{"owner" => owner, "name" => name, "source" => "runtime", "policy" => %{}}
    {:ok, Map.put(entry, "agents", [])}
  end

  defp reply("secrets.put", %{"value" => "refused"}),
    do: {:error, Wardrik.Error.new(:forbidden, "You can't save secrets of acme.")}

  defp reply("secrets.put", _input), do: {:ok, nil}

  defp reply("workflows.list", %{"owner" => "deployment"}) do
    older =
      "deployment"
      |> workflow_entry("older", "runtime")
      |> Map.delete("jobs")

    {:ok, %{"workflows" => [workflow_entry("deployment", "nightly", "config"), older]}}
  end

  defp reply("workflows.list", %{"owner" => owner}),
    do: {:ok, %{"workflows" => [workflow_entry(owner, "fix-issue", "runtime")]}}

  defp reply("workflows.check", %{"workflow" => %{"jobs" => jobs}}) when not is_map(jobs),
    do: {:ok, %{"valid" => false, "problem" => "The workflow doesn't read: jobs is a map."}}

  defp reply("workflows.check", _input), do: {:ok, %{"valid" => true}}

  defp reply("workflows.put", %{"owner" => owner, "name" => name, "workflow" => workflow}),
    do:
      {:ok,
       %{
         "owner" => owner,
         "name" => name,
         "source" => "runtime",
         "workflow" => workflow,
         "jobs" => []
       }}

  defp reply("workflows.remove", %{"owner" => owner, "name" => name}),
    do: {:ok, workflow_entry(owner, name, "runtime")}

  defp reply("workflows.run", %{"owner" => owner}),
    do: {:ok, workflow_run(owner, "wfr_new", "running")}

  defp reply("workflow_runs.list", %{"owner" => owner, "name" => "older"}) do
    run =
      owner
      |> build_older_run()
      |> Map.delete("jobs")

    {:ok, %{"runs" => [run]}}
  end

  defp reply("workflow_runs.list", %{"owner" => owner}) do
    run =
      owner
      |> workflow_run("wfr_1", "failure")
      |> Map.delete("jobs")

    {:ok, %{"runs" => [run]}}
  end

  defp reply("workflow_runs.stats", %{"name" => name}) do
    review = %{
      "id" => "review",
      "name" => "Review the change",
      "runs" => 4,
      "success" => 4,
      "duration_ms" => %{"p50" => 4200, "p95" => 9000},
      "usage" => %{"input_tokens" => 40_000, "output_tokens" => 2000, "micro_usd" => 80_000}
    }

    test = %{
      "id" => "test",
      "name" => "test",
      "runs" => 4,
      "success" => 3,
      "duration_ms" => %{"p50" => 12_000, "p95" => 30_000},
      "sent_back" => 2,
      "iterations" => %{"p50" => 1, "p95" => 2},
      "steps" => [review]
    }

    {:ok,
     %{
       "workflow" => name,
       "runs" => 4,
       "success" => 3,
       "duration_ms" => %{"p50" => 65_000, "p95" => 90_000},
       "jobs" => [test]
     }}
  end

  defp reply("workflow_runs.get", %{"owner" => owner, "run" => "wfr_older"}),
    do: {:ok, build_older_run(owner)}

  defp reply("workflow_runs.get", %{"owner" => owner, "run" => "wfr_live"}),
    do: {:ok, workflow_run(owner, "wfr_live", "running")}

  defp reply("workflow_runs.get", %{"owner" => owner, "run" => "wfr_new"}),
    do: {:ok, workflow_run(owner, "wfr_new", "running")}

  defp reply("workflow_runs.get", %{"owner" => owner, "run" => id}),
    do: {:ok, workflow_run(owner, id, "failure")}

  defp reply("workflow_runs.rerun", %{"owner" => owner, "run" => id}),
    do: {:ok, workflow_run(owner, id, "running")}

  defp reply("workflow_runs.cancel", %{"owner" => owner, "run" => id}),
    do: {:ok, workflow_run(owner, id, "cancelled")}

  defp reply("workflows.secrets", %{"owner" => "acme", "name" => "fix-issue"}),
    do:
      {:ok,
       %{
         "secrets" => [
           %{"name" => "HOOK_SECRET", "use" => "webhook", "principal" => "acme", "found" => true},
           %{"name" => "GITHUB_TOKEN", "use" => "steps", "principal" => "ana", "found" => false}
         ]
       }}

  defp reply("workflows.secrets", %{"name" => "older"}),
    do: {:error, Wardrik.Error.new(:not_found, "There's no operation workflows.secrets.")}

  defp reply("workflows.secrets", _input), do: {:ok, %{"secrets" => []}}

  defp reply("secrets.list", %{"owner" => "acme"}),
    do: {:ok, %{"secrets" => [%{"name" => "GITHUB_TOKEN", "purpose" => "api_key"}]}}

  defp reply("secrets.list", %{"owner" => "sealed"}),
    do: {:ok, %{"secrets" => [%{"name" => "DEVTO_API_KEY", "purpose" => "api_key"}]}}

  defp reply("secrets.list", _input), do: {:ok, %{"secrets" => []}}

  defp reply(_id, _input), do: {:error, Wardrik.Error.new(:forbidden, "Not in this test.")}

  defp workflow_entry(owner, "nightly" = name, source) do
    workflow = %{
      "name" => name,
      "on" => %{"webhook" => %{"verify" => "hmac", "secret" => "${HOOK_SECRET}"}},
      "jobs" => %{"build" => %{"steps" => [%{"run" => "mix compile"}]}}
    }

    job = %{
      "id" => "build",
      "name" => "build",
      "needs" => [],
      "if" => "success()",
      "send_back" => nil,
      "steps" => [%{"id" => "step-1", "name" => "mix compile"}]
    }

    %{
      "owner" => owner,
      "name" => name,
      "source" => source,
      "workflow" => workflow,
      "jobs" => [job]
    }
  end

  defp workflow_entry(owner, name, source) do
    workflow = %{
      "name" => name,
      "on" => %{
        "workflow_dispatch" => %{
          "inputs" => %{
            "issue" => %{"required" => true, "description" => "The issue to fix."},
            "level" => %{"type" => "choice", "options" => ["low", "high"], "default" => "low"},
            "dry" => %{"type" => "boolean"}
          }
        }
      },
      "jobs" => %{"test" => %{"runs-on" => "box", "steps" => [%{"run" => "mix test"}]}}
    }

    job = %{
      "id" => "test",
      "name" => "test",
      "needs" => [],
      "if" => "success()",
      "send_back" => nil,
      "steps" => [%{"id" => "step-1", "name" => "mix test"}]
    }

    %{
      "owner" => owner,
      "name" => name,
      "source" => source,
      "workflow" => workflow,
      "jobs" => [job]
    }
  end

  defp follow_run(%{"owner" => owner, "run" => "wfr_live"}) do
    run = workflow_run(owner, "wfr_live", "success")
    [{update_in(run, ["jobs"], &Enum.map(&1, fn job -> %{job | "status" => "success"} end)), nil}]
  end

  defp follow_run(%{"run" => "wfr_new"}), do: []

  defp follow_run(input) do
    {:ok, run} = reply("workflow_runs.get", input)
    [{run, nil}]
  end

  defp build_older_run(owner) do
    run = workflow_run(owner, "wfr_older", "failure")
    jobs = Enum.map(run["jobs"], &Map.delete(&1, "if"))

    run
    |> Map.merge(%{"workflow" => "older", "jobs" => jobs})
    |> Map.delete("title")
  end

  defp workflow_run(owner, id, status) do
    step = %{
      "id" => "step-1",
      "name" => "step-1",
      "outcome" => "failure",
      "conclusion" => "failure",
      "outputs" => %{},
      "summary" => "",
      "log" => "1 test, 1 failure",
      "usage" => %{"input_tokens" => 1200, "output_tokens" => 300, "micro_usd" => 4000},
      "started_at" => "2026-12-22T10:00:00Z",
      "finished_at" => "2026-12-22T10:00:04.200Z"
    }

    build = %{
      "id" => "build",
      "name" => "Build the app",
      "needs" => [],
      "send_back" => nil,
      "sent_back" => %{"from" => "test", "iteration" => 2},
      "status" => "success",
      "attempt" => 2,
      "error" => nil,
      "matrix" => nil,
      "steps" => [%{step | "outcome" => "success", "conclusion" => "success", "log" => "built"}],
      "outputs" => %{},
      "started_at" => "2026-12-22T10:00:00Z",
      "finished_at" => "2026-12-22T10:01:05Z"
    }

    job = %{
      "id" => "test",
      "name" => "test",
      "needs" => ["build"],
      "send_back" => %{"to" => "build", "max_iterations" => 3},
      "sent_back" => nil,
      "status" => "failure",
      "attempt" => 2,
      "error" => nil,
      "matrix" => nil,
      "steps" => [step],
      "outputs" => %{},
      "started_at" => "2026-12-22T10:01:05Z",
      "finished_at" => "2026-12-22T10:01:17Z"
    }

    %{
      "id" => id,
      "title" => "Fix issue 42",
      "owner" => owner,
      "workflow" => "fix-issue",
      "status" => status,
      "principal" => "acme/@ana",
      "inputs" => %{"issue" => "42"},
      "started_at" => "2026-12-22T10:00:00Z",
      "finished_at" => nil,
      "jobs" => [build, job]
    }
  end

  defp describe_file(path, content),
    do: %{
      "path" => path,
      "version" => "v1",
      "bytes" => byte_size(content),
      "by" => "triage",
      "at" => Map.get(@written, path, "2026-11-10T18:00:00Z"),
      "labels" => []
    }

  defp list_threads do
    for day <- 0..11 do
      started = 1_794_787_200 - day * 86_400

      at =
        started
        |> DateTime.from_unix!()
        |> DateTime.to_iso8601()

      %{
        "agent" => "digest",
        "id" => "slack.T0123.C024BE91L.#{started}.000100",
        "title" => "Digest for day #{day}",
        "sender" => %{"id" => "ana"},
        "started_at" => at,
        "last_message_at" => at,
        "status" => "idle",
        "waiting" => 0
      }
    end
  end

  @impl true
  def stream(%Request{operation: "agent.timeline", input: input}) do
    Agent.update(__MODULE__, &[{:stream, "agent.timeline", input} | &1])
    {:ok, page} = reply("agent.timeline", input)
    {:ok, [{Map.delete(page, "cursor"), nil}]}
  end

  def stream(%Request{operation: "workflow_runs.get", input: input}) do
    Agent.update(__MODULE__, &[{:stream, "workflow_runs.get", input} | &1])
    {:ok, follow_run(input)}
  end

  def stream(%Request{operation: id, input: input}) do
    Agent.update(__MODULE__, &[{:stream, id, input} | &1])

    {:ok,
     [
       {%{"id" => "e1", "type" => "wardrik.message.delta", "data" => %{"text" => "Hi"}}, "c1"},
       {%{"id" => "e2", "type" => "wardrik.run.started"}, "c2"},
       {%{"id" => "e3", "type" => "wardrik.run.completed"}, "c3"}
     ]}
  end

  @impl true
  def follow(_follow, _opts), do: []

  @impl true
  def offer(%Wardrik.Server.Offer{}), do: :ok

  @impl true
  def answer(_call, _message), do: :ok

  defp read_triggers("planner"),
    do: [
      %{
        "name" => "kickoff",
        "at" => "2026-12-27T09:00",
        "timezone" => "Europe/Berlin",
        "prompt" => "Plan the week.",
        "ask_in" => "cnv_week",
        "history" => "clear"
      }
    ]

  defp read_triggers("watcher"),
    do: [
      %{
        "name" => "releases",
        "feed" => "https://github.com/wardrik-dev/wardrik/releases.atom",
        "every" => "1h",
        "prompt" => "Read the release."
      },
      %{"name" => "deploys", "webhook" => %{"verify" => "shared"}, "prompt" => "A deploy."}
    ]

  defp read_triggers(_agent),
    do: [%{"name" => "sweep", "every" => "*/30 * * * *", "prompt" => "Sweep."}]
end

defmodule Wardrik.EventLog.EncoderTest do
  use ExUnit.Case, async: true

  import Wardrik.EventLog.Test.Protocol

  alias Wardrik.EventLog.Encoder
  alias Wardrik.Principal
  alias Wardrik.ToolCall
  alias WardrikCore.Event
  alias WardrikCore.Span

  @agent "acme/triage"

  setup do
    turn = Span.root()
    %{turn: turn, step: Span.child(turn)}
  end

  defp event(name, metadata, measurements \\ %{}) do
    %Event{
      name: name,
      time: DateTime.utc_now(),
      metadata: Map.put(metadata, :agent_id, @agent),
      measurements: measurements
    }
  end

  defp core(name, metadata, measurements \\ %{}),
    do: event([:wardrik_core | name], metadata, measurements)

  defp encode(event) do
    for cloud_event <- Encoder.encode(event, "local"), do: valid!(cloud_event)
  end

  defp one(event) do
    assert [cloud_event] = encode(event)
    cloud_event
  end

  defp response(message, extra \\ []),
    do:
      struct!(
        ReqLLM.Response,
        [id: "resp_1", model: "claude-haiku-4-5", context: nil, message: message] ++ extra
      )

  defp duration(ms), do: %{duration: System.convert_time_unit(ms, :millisecond, :native)}

  describe "the envelope" do
    test "names the agent, a UUIDv7, the span and the one above it", %{step: step, turn: turn} do
      event = one(core([:step, :start], %{step: {:step, "summarize"}, span: step}))

      assert event["source"] == "wardrik://local/agents/acme%2Ftriage"
      assert event["agent"] == "acme/triage"
      refute Map.has_key?(event, "conversation")

      assert event["id"] =~
               ~r/^[0-9a-f]{8}-[0-9a-f]{4}-7[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/

      assert event["traceparent"] == "00-#{turn.trace}-#{step.id}-01"
      assert event["parentspanid"] == turn.id
      assert event["dataschema"] == "urn:wardrik:schema:v1:step.started"
    end

    test "names the conversation of a conversation's event" do
      event = one(core([:agent, :stop], %{reason: :normal, conversation: "C/1"}))

      assert %{"agent" => "acme/triage", "conversation" => "C/1"} = event
      assert event["source"] == "wardrik://local/agents/acme%2Ftriage"
      refute Map.has_key?(event["data"], "conversation")
    end

    test "starts a trace of its own for an event outside a turn" do
      event = one(core([:agent, :stop], %{reason: :normal}))

      assert event["traceparent"] =~ ~r/^00-[0-9a-f]{32}-[0-9a-f]{16}-01$/
      refute Map.has_key?(event, "parentspanid")
    end

    test "puts the event's place in its log" do
      event =
        [:agent, :stop]
        |> core(%{reason: :normal})
        |> one()
        |> Wardrik.EventLog.CloudEvent.put_sequence(42)

      assert event["sequence"] == "000000000042"
    end
  end

  describe "the agent and its messages" do
    test "says the agent started, and how it stands" do
      assert %{"type" => "wardrik.agent.started", "data" => %{"status" => "parked"}} =
               one(core([:agent, :start], %{state: :waiting}))

      assert %{"data" => %{"status" => "running"}} = one(core([:agent, :start], %{state: :due}))
    end

    test "says which conversation started, only for a conversation" do
      assert %{"data" => data} = one(core([:agent, :start], %{state: :idle}))
      assert data["agent"] == %{"id" => "acme/triage"}
      refute Map.has_key?(data, "conversation")

      assert %{"data" => %{"conversation" => %{"id" => "C1"}}} =
               one(core([:agent, :start], %{state: :idle, conversation: "C1"}))
    end

    test "says who sent a message" do
      jon = %Principal{id: "user:jon", attributes: %{name: "Jon"}}
      message = ReqLLM.Context.user("What changed?", %{id: "msg_1", principal: jon})

      assert %{
               "type" => "wardrik.message.created",
               "subject" => "messages/msg_1",
               "data" => %{
                 "message" => %{
                   "id" => "msg_1",
                   "role" => "user",
                   "parts" => [%{"type" => "text", "content" => "What changed?"}]
                 },
                 "sender" => %{"id" => "user:jon", "name" => "Jon"}
               }
             } = one(core([:message, :queued], %{message: message}))
    end

    test "says which trigger sent a message, and nothing for one no trigger sent" do
      fired = ReqLLM.Context.user("Check the inbox.", %{id: "msg_1", trigger: "daily"})
      asked = ReqLLM.Context.user("Hi.", %{id: "msg_2"})

      assert %{"data" => %{"trigger" => "daily"}} =
               one(core([:message, :queued], %{message: fired}))

      assert %{"data" => data} = one(core([:message, :queued], %{message: asked}))
      refute Map.has_key?(data, "trigger")
    end
  end

  describe "runs" do
    test "start, resume, and carry on after a restart with nothing to say", %{turn: turn} do
      assert %{
               "type" => "wardrik.run.started",
               "subject" => "runs/" <> trace,
               "data" => %{"run" => %{"message_ids" => ["msg_1"]}}
             } = one(core([:turn, :start], %{kind: :run, span: turn, message_ids: ["msg_1"]}))

      assert trace == turn.trace

      assert %{"data" => %{"run" => %{"triggers" => ["daily"]}}} =
               one(
                 core([:turn, :start], %{
                   kind: :run,
                   span: turn,
                   message_ids: ["msg_1"],
                   triggers: ["daily"]
                 })
               )

      assert %{"type" => "wardrik.run.resumed"} =
               one(core([:turn, :start], %{kind: :resume, span: turn}))

      assert [] = encode(core([:turn, :start], %{kind: :recover, span: turn}))
    end

    test "complete with what they answered", %{turn: turn} do
      messages = [ReqLLM.Context.assistant("Three commits landed.")]

      assert %{
               "type" => "wardrik.run.completed",
               "data" => %{"messages" => [%{"role" => "assistant"}]}
             } =
               one(
                 core([:turn, :stop], %{kind: :run, span: turn, outcome: :ok, messages: messages})
               )
    end

    test "say plainly what a call waits on when its reason has no message", %{turn: turn} do
      parked = [{%ToolCall{id: "c1", name: "echo"}, {:park, %URI{host: "x.test"}}}]

      assert %{
               "data" => %{
                 "interrupts" => [
                   %{
                     "reason" => "tool_approval",
                     "message" => "This call waits for a person to approve it."
                   }
                 ]
               }
             } =
               one(
                 core([:turn, :stop], %{
                   kind: :run,
                   span: turn,
                   outcome: :park,
                   reason: {:tool_calls, parked}
                 })
               )
    end

    test "list what they wait on", %{turn: turn} do
      parked = [
        {%ToolCall{id: "c1", name: "books__pay", arguments: %{"amount" => 1200}},
         {:park, %{interrupt: "tool_approval", message: "Pay $1,200?", labels: ["outside"]}}},
        {%ToolCall{id: "c2", name: "github__list"},
         {:park, Wardrik.Credentials.Authorization.new("github", "https://x.test/1")}},
        {%ToolCall{id: "c3", name: "mail__send"}, {:park, :in_doubt}},
        {%ToolCall{id: "c4", name: "echo"}, {:ok, "done"}},
        {%ToolCall{id: "c5", name: "claude", arguments: %{"task" => "Fix it."}},
         {:park,
          %{
            interrupt: "tool_approval",
            message: "claude/execute needs your approval.",
            call: %ToolCall{
              id: "c5:t1",
              name: "claude__execute",
              arguments: %{"command" => "mix test"}
            }
          }}}
      ]

      %{"data" => %{"interrupts" => interrupts}} =
        one(
          core([:turn, :stop], %{
            kind: :run,
            span: turn,
            outcome: :park,
            reason: {:tool_calls, parked}
          })
        )

      assert [
               %{
                 "id" => "c1",
                 "reason" => "tool_approval",
                 "message" => "Pay $1,200?",
                 "name" => "books__pay",
                 "arguments" => %{"amount" => 1200},
                 "labels" => ["outside"]
               },
               %{
                 "id" => "c2",
                 "reason" => "authorization",
                 "message" => "Sign in to github at https://x.test/1."
               },
               %{"id" => "c3", "reason" => "in_doubt", "tool_call_id" => "c3"},
               %{
                 "id" => "c5",
                 "tool_call_id" => "c5",
                 "name" => "claude__execute",
                 "arguments" => %{"command" => "mix test"}
               }
             ] = interrupts

      model = %{interrupt: "model_approval", message: "Over budget."}

      assert %{
               "data" => %{
                 "interrupts" => [%{"id" => "model", "reason" => "model_approval"} = asked]
               }
             } =
               one(core([:turn, :stop], %{kind: :run, span: turn, outcome: :park, reason: model}))

      refute Map.has_key?(asked, "tool_call_id")
      refute Map.has_key?(asked, "arguments")
      refute Map.has_key?(asked, "labels")
    end

    test "are cancelled, reach their deadline, or fail", %{turn: turn} do
      stopped = %{kind: :run, span: turn, kept: 2, dropped: 0}

      assert %{
               "type" => "wardrik.run.cancelled",
               "data" => %{"kept" => 2, "dropped" => 0, "duration_ms" => 1500}
             } =
               one(core([:turn, :stop], Map.put(stopped, :outcome, :interrupted), duration(1500)))

      assert %{"type" => "wardrik.run.deadline_exceeded", "data" => %{"message_count" => 2}} =
               one(core([:turn, :stop], Map.put(stopped, :outcome, :timeout), duration(10)))

      assert %{
               "type" => "wardrik.run.failed",
               "data" => %{"error" => %{"type" => "rate_limited"}}
             } =
               one(
                 core([:turn, :stop], %{
                   kind: :run,
                   span: turn,
                   outcome: :error,
                   reason: {:rate_limited, 30}
                 })
               )

      assert %{"data" => %{"error" => %{"type" => "crash"}}} =
               one(core([:turn, :stop], %{kind: :run, span: turn, outcome: :crash}))
    end
  end

  describe "model calls" do
    test "start, stream, and complete as one message", %{step: step} do
      id = "msg_" <> step.id

      assert %{
               "type" => "wardrik.message.started",
               "data" => %{
                 "message" => %{"id" => ^id},
                 "request" => %{"model" => "claude-haiku-4-5"},
                 "provider" => %{"name" => "anthropic"}
               }
             } =
               one(
                 core([:step, :start], %{
                   step: :generate,
                   span: step,
                   model: "anthropic:claude-haiku-4-5"
                 })
               )

      assert %{
               "type" => "wardrik.message.delta",
               "data" => %{"message" => %{"id" => ^id}, "delta" => "Thr"}
             } =
               one(core([:message, :delta], %{kind: :content, span: step, text: "Thr"}))

      assert %{"type" => "wardrik.reasoning.delta"} =
               one(core([:message, :delta], %{kind: :thinking, span: step, text: "hm"}))

      call = ReqLLM.ToolCall.new("c1", "github__list", ~s({"repo":"wardrik"}))
      answer = ReqLLM.Context.assistant("", tool_calls: [call])

      measurements =
        800
        |> duration()
        |> Map.merge(%{input_tokens: 120, output_tokens: 30, cache_read_tokens: 90, usd: 0.0015})

      assert %{
               "type" => "wardrik.message.completed",
               "data" => %{
                 "status" => "ok",
                 "message" => %{
                   "id" => ^id,
                   "parts" => [
                     %{"type" => "tool_call", "id" => "c1", "arguments" => %{"repo" => "wardrik"}}
                   ]
                 },
                 "response" => %{
                   "model" => "claude-haiku-4-5",
                   "finish_reasons" => ["tool_calls"]
                 },
                 "provider" => %{"name" => "anthropic"},
                 "usage" => %{
                   "input_tokens" => 120,
                   "output_tokens" => 30,
                   "cache_read" => %{"input_tokens" => 90}
                 },
                 "cost" => %{"micro_usd" => 1500, "source" => "catalog"}
               }
             } =
               one(
                 core(
                   [:step, :stop],
                   %{
                     step: :generate,
                     span: step,
                     status: :ok,
                     model: "smart",
                     called_model: "anthropic:claude-haiku-4-5",
                     response: response(answer, finish_reason: :tool_calls)
                   },
                   measurements
                 )
               )
    end

    test "cost null when nobody prices the model, and nothing when it never answered", %{
      step: step
    } do
      answered = %{
        step: :generate,
        span: step,
        status: :ok,
        response: response(ReqLLM.Context.assistant("hi"))
      }

      unpriced =
        5
        |> duration()
        |> Map.put(:unpriced_calls, 1)

      assert %{"data" => %{"cost" => nil}} = one(core([:step, :stop], answered, unpriced))

      failed =
        core(
          [:step, :stop],
          %{step: :generate, span: step, status: :error, reason: :timeout},
          duration(5)
        )

      assert %{"data" => %{"status" => "error", "error" => %{"type" => "timeout"}} = data} =
               one(failed)

      refute Map.has_key?(data, "cost")
    end
  end

  describe "subagents" do
    test "start, and complete with their answer or fail with why", %{step: step} do
      agent = %{name: "researcher"}

      assert %{
               "type" => "wardrik.subagent.started",
               "data" => %{"agent" => %{"name" => "researcher"}, "prompt" => "Look"}
             } = one(core([:subagent, :started], %{span: step, agent: agent, prompt: "Look"}))

      call = %ToolCall{id: "call_1", name: "search", arguments: %{"q" => "news"}}
      progress = %{span: step, agent: agent, call: call, tool_calls: 1}

      assert %{
               "type" => "wardrik.subagent.progress",
               "data" => %{"tool" => %{"name" => "search"}, "tool_calls" => 1}
             } = one(core([:subagent, :progress], progress))

      completed = %{
        span: step,
        agent: agent,
        message: ReqLLM.Context.assistant("Found it."),
        duration_ms: 12,
        tool_calls: 3,
        measurements: %{input_tokens: 30, output_tokens: 6, usd: 0.02}
      }

      assert %{
               "type" => "wardrik.subagent.completed",
               "data" => %{
                 "message" => %{"parts" => [%{"content" => "Found it."}]},
                 "tool_calls" => 3,
                 "usage" => %{"input_tokens" => 30, "output_tokens" => 6},
                 "cost" => %{"micro_usd" => 20_000}
               }
             } = one(core([:subagent, :completed], completed))

      failed = %{
        span: step,
        agent: agent,
        error: "It came to a call.",
        duration_ms: 3,
        tool_calls: 0,
        measurements: %{}
      }

      assert %{
               "data" =>
                 %{
                   "error" => %{"message" => "It came to a call."},
                   "duration_ms" => 3,
                   "tool_calls" => 0,
                   "cost" => nil
                 } = data
             } = one(core([:subagent, :failed], failed))

      refute Map.has_key?(data, "usage")
    end
  end

  describe "tool calls and steps" do
    test "end in an error when a call is stopped, or dies" do
      call = %ToolCall{id: "c7", name: "block"}

      assert %{
               "type" => "wardrik.tool_call.completed",
               "subject" => "tool_calls/c7",
               "data" => %{
                 "status" => "error",
                 "error" => %{"message" => "The call was stopped before it finished."}
               }
             } = one(core([:tool_call, :exit], %{call: call, reason: :killed}))

      assert %{"data" => %{"status" => "error", "error" => %{"message" => message}}} =
               one(core([:tool_call, :exit], %{call: call, reason: :timeout}))

      assert message =~ "timeout"
    end

    test "start and complete, with what the tool cost", %{step: step} do
      call = %ToolCall{id: "c1", name: "github__list", arguments: %{"repo" => "wardrik"}}

      measurements =
        3
        |> duration()
        |> Map.put(:usd, 0.01)

      assert %{
               "type" => "wardrik.tool_call.started",
               "subject" => "tool_calls/c1",
               "data" => %{"decided" => %{"by" => "default"}}
             } =
               one(core([:step, :start], %{step: {:tool_call, call}, span: step}))

      assert %{
               "data" => %{
                 "status" => "ok",
                 "tool" => %{"call" => %{"result" => "3 commits"}},
                 "cost" => %{"micro_usd" => 10_000, "source" => "tool"}
               }
             } =
               one(
                 core(
                   [:step, :stop],
                   %{
                     step: {:tool_call, call},
                     span: step,
                     status: :ok,
                     response: {:ok, "3 commits"}
                   },
                   measurements
                 )
               )

      labelled = %ReqLLM.ToolResult{output: "a note", metadata: %{labels: ["outside"]}}

      assert %{"data" => %{"tool" => %{"call" => %{"result" => "a note"}}}} =
               one(
                 core([:step, :stop], %{
                   step: {:tool_call, call},
                   span: step,
                   status: :ok,
                   response: {:ok, labelled}
                 })
               )

      assert %{"data" => %{"status" => "error", "error" => %{"message" => "Not found"}}} =
               one(
                 core(
                   [:step, :stop],
                   %{
                     step: {:tool_call, call},
                     span: step,
                     status: :ok,
                     response: {:error, "Not found"}
                   },
                   duration(3)
                 )
               )

      assert [] =
               encode(
                 core([:step, :stop], %{
                   step: {:tool_call, call},
                   span: step,
                   status: :park,
                   reason: :in_doubt
                 })
               )
    end

    test "name each question a judge answered", %{step: step} do
      judged = %{
        step: {:evaluate, "typesafe:jev-latest"},
        span: step,
        status: :ok,
        response: {:ok, %{"q0" => %{"probability" => 0.86}}},
        attributes: %{"wardrik.evaluation.questions" => %{"q0" => "Does it read secrets?"}}
      }

      assert %{
               "type" => "wardrik.evaluation.completed",
               "data" => %{
                 "answers" => %{"q0" => %{"probability" => 0.86}},
                 "questions" => %{"q0" => "Does it read secrets?"}
               }
             } = one(core([:step, :stop], judged, duration(140)))
    end

    test "say a model call or a tool call is tried again", %{step: step} do
      retry = %{span: step, attempt: 1, attempts: 6, wait_ms: 800, reason: :timeout}

      assert %{
               "type" => "wardrik.message.retrying",
               "data" => %{
                 "message" => %{"id" => "msg_" <> _id},
                 "attempt" => 1,
                 "wait_ms" => 800,
                 "error" => %{"type" => "timeout"}
               }
             } = one(core([:message, :retrying], retry))

      call = %ToolCall{id: "c2", name: "github__list", arguments: %{}}
      crashed = %{retry | reason: %RuntimeError{message: "blip"}}

      assert %{
               "type" => "wardrik.tool_call.retrying",
               "subject" => "tool_calls/c2",
               "data" => %{
                 "tool" => %{"name" => "github__list", "call" => %{"id" => "c2"}},
                 "error" => %{"type" => "RuntimeError", "message" => "blip"}
               }
             } = one(core([:tool_call, :retrying], Map.put(crashed, :call, call)))
    end

    test "a call that a recovered run didn't run again says its result is replayed", %{step: step} do
      call = %ToolCall{id: "c1", name: "refund", arguments: %{"usd" => 25}}
      replayed = %{span: step, call: call, response: {:ok, "re_1"}}

      assert %{
               "type" => "wardrik.tool_call.completed",
               "subject" => "tool_calls/c1",
               "data" => %{
                 "replayed" => true,
                 "status" => "ok",
                 "tool" => %{"name" => "refund", "call" => %{"id" => "c1", "result" => "re_1"}}
               }
             } = one(core([:tool_call, :replayed], replayed))
    end

    test "arguments past 64 KiB keep their short fields, and say so", %{step: step} do
      call = %ToolCall{
        id: "c1",
        name: "write",
        arguments: %{"path" => "notes/a.md", "text" => String.duplicate("a", 70_000)}
      }

      assert %{
               "data" => %{
                 "tool" => %{
                   "call" => %{
                     "truncated" => true,
                     "arguments" => %{"path" => "notes/a.md", "text" => text}
                   }
                 }
               }
             } =
               one(core([:step, :start], %{step: {:tool_call, call}, span: step}))

      assert byte_size(text) == 60 * 1024
    end

    test "a model call that waits writes nothing, since it runs again once answered", %{
      step: step
    } do
      assert [] =
               encode(
                 core(
                   [:step, :stop],
                   %{step: :generate, span: step, status: :park, reason: %URI{}},
                   duration(2)
                 )
               )
    end

    test "a named step that waits writes nothing, not a failure", %{step: step} do
      assert [] =
               encode(
                 core(
                   [:step, :stop],
                   %{step: {:step, "notify"}, span: step, status: :park, reason: %URI{}},
                   duration(2)
                 )
               )
    end

    test "a named step completes, or fails when it raises", %{step: step} do
      assert %{"type" => "wardrik.step.completed", "data" => %{"status" => "ok"}} =
               one(
                 core(
                   [:step, :stop],
                   %{step: {:step, "summarize"}, span: step, status: :ok},
                   duration(2)
                 )
               )

      assert %{
               "data" => %{
                 "status" => "error",
                 "error" => %{"type" => "RuntimeError", "message" => "boom"}
               }
             } =
               one(
                 core(
                   [:step, :exception],
                   %{
                     step: {:step, "summarize"},
                     span: step,
                     kind: :error,
                     reason: %RuntimeError{message: "boom"}
                   },
                   duration(2)
                 )
               )

      assert [] =
               encode(
                 core(
                   [:step, :exception],
                   %{step: :turn, span: step, kind: :error, reason: :boom},
                   duration(2)
                 )
               )
    end
  end

  describe "events packages emit" do
    test "pass through as the protocol's, with their metadata as data", %{step: step} do
      denied = %{
        span: step,
        tool: %{name: "shell__exec", call: %{id: "c9"}},
        reason: "No shell.",
        decided: %{by: "hook"}
      }

      assert %{
               "type" => "wardrik.tool_call.denied",
               "subject" => "tool_calls/c9",
               "data" => %{"reason" => "No shell."} = data
             } =
               one(event([:wardrik, :tool_call, :denied], denied))

      refute Map.has_key?(data, "span")

      decided = %{
        span: step,
        call: %ToolCall{id: "c9", name: "shell__exec", arguments: %{"command" => "ls"}},
        resources: ["/tmp"],
        annotations: %{gated: true},
        labels: ["outside"],
        decision: %{effect: :deny, cause: :rule, rule: "shell/*", message: "No shell."}
      }

      assert %{
               "type" => "wardrik.tool_call.decided",
               "subject" => "tool_calls/c9",
               "data" => %{
                 "tool" => %{
                   "name" => "shell__exec",
                   "call" => %{"id" => "c9", "arguments" => %{"command" => "ls"}}
                 },
                 "resources" => ["/tmp"],
                 "annotations" => %{"gated" => true},
                 "labels" => ["outside"],
                 "decision" => %{"effect" => "deny", "cause" => "rule"}
               }
             } =
               one(event([:wardrik, :tool_call, :decided], decided))

      resolved = %{
        span: step,
        interrupt: %{id: "c1", tool_call_id: "c1"},
        decision: "approved",
        resolved_by: %Principal{id: "user:maria"}
      }

      assert %{
               "subject" => "interrupts/c1",
               "data" => %{"resolved_by" => %{"id" => "user:maria"}}
             } =
               one(event([:wardrik, :interrupt, :resolved], resolved))
    end

    test "encode none that aren't the protocol's, or aren't an agent's" do
      assert [] = encode(event([:wardrik_policy, :decision], %{}))
      assert [] = encode(core([:turn, :checkpoint], %{}))

      assert [] =
               Encoder.encode(
                 %Event{name: [:wardrik, :run, :started], time: DateTime.utc_now()},
                 "local"
               )
    end
  end
end

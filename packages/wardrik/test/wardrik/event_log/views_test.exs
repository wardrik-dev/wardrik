defmodule Wardrik.EventLog.ViewsTest do
  use ExUnit.Case, async: true

  alias Wardrik.EventLog.Activity
  alias Wardrik.EventLog.Heads
  alias Wardrik.EventLog.Runs
  alias Wardrik.EventLog.Timeline
  alias Wardrik.EventLog.View

  @run "0af7651916cd43dd8448eb211c80319c"
  @at "2026-10-22T09:00:00Z"

  defp event(type, data, time \\ @at) do
    %{
      "type" => "wardrik." <> type,
      "data" => data,
      "time" => time,
      "traceparent" => "00-#{@run}-b7ad6b7169203331-01"
    }
  end

  defp tool(id, extra \\ %{}),
    do: %{"tool" => %{"name" => "search", "call" => Map.put(extra, "id", id)}}

  defp run, do: %{"run" => %{"id" => @run, "message_ids" => ["msg_1"]}}

  defp doing(activity),
    do:
      Enum.map(
        activity["doing"],
        &(&1["type"] <> " " <> (get_in(&1, ["tool", "call", "id"]) || ""))
      )

  describe "activity" do
    test "is every tool call running, oldest first, then the last to settle" do
      activity =
        View.fold(
          [
            event("run.started", run()),
            event("tool_call.started", tool("a")),
            event("tool_call.started", tool("b"), "2026-10-22T09:00:05.000000Z")
          ],
          Activity
        )

      assert doing(activity) == ["wardrik.tool_call.started a", "wardrik.tool_call.started b"]

      assert [%{"since" => @at, "run" => @run}, %{"since" => later}] = activity["doing"]
      assert later == "2026-10-22T09:00:05.000000Z"

      activity =
        "tool_call.completed"
        |> event(tool("a"))
        |> Activity.handle_event(activity)

      assert doing(activity) == ["wardrik.tool_call.started b"]

      activity =
        "tool_call.denied"
        |> event(tool("b"))
        |> Activity.handle_event(activity)

      assert doing(activity) == ["wardrik.tool_call.denied b"]

      activity =
        "tool_call.completed"
        |> event(tool("c"))
        |> Activity.handle_event(activity)

      assert doing(activity) == ["wardrik.tool_call.completed c"]
    end

    test "keeps a tool call that runs again as one call" do
      activity =
        View.fold(
          [
            event("run.started", run()),
            event("tool_call.started", tool("a")),
            event("tool_call.started", tool("b")),
            event("tool_call.retrying", tool("a")),
            event("tool_call.started", tool("a"))
          ],
          Activity
        )

      assert doing(activity) == ["wardrik.tool_call.started b", "wardrik.tool_call.started a"]
    end

    test "counts the messages waiting, and goes idle when a run ends" do
      activity =
        View.fold(
          [
            event("message.created", %{"message" => %{"id" => "msg_1"}}),
            event("message.created", %{"message" => %{"id" => "msg_2"}}),
            event("run.started", run(), "2026-10-22T09:00:01Z"),
            event("run.interrupted", %{"interrupts" => [%{"id" => "model"}]})
          ],
          Activity,
          since: ~U[2026-10-22 08:00:00Z]
        )

      assert %{"pending" => 1, "doing" => [%{"interrupts" => [%{"id" => "model"}]}]} = activity

      activity =
        "run.cancelled"
        |> event(%{"dropped" => 3}, "2026-10-22T09:00:02Z")
        |> Activity.handle_event(activity)

      assert activity == %{"doing" => [], "pending" => 0, "since" => "2026-10-22T09:00:02Z"}
      assert Activity.handle_event(%{"type" => "wardrik.message.delta"}, activity) == activity
    end

    test "forgets what a stopped process was doing when the agent starts again" do
      running =
        View.fold(
          [
            event("run.started", run()),
            event("tool_call.started", tool("a")),
            event("agent.started", %{"status" => "idle"})
          ],
          Activity
        )

      assert running["doing"] == []

      parked =
        View.fold(
          [
            event("run.started", run()),
            event("run.interrupted", %{"interrupts" => [%{"id" => "model"}]}),
            event("agent.started", %{"status" => "parked"})
          ],
          Activity
        )

      assert [%{"interrupts" => [%{"id" => "model"}]}] = parked["doing"]
    end

    test "forgets the calls a stopped process was running, and keeps the calls a parked run waits on" do
      stopped =
        View.fold(
          [
            event("run.started", run()),
            event("tool_call.started", tool("a")),
            event("agent.stopped", %{"agent" => %{"id" => "agt_1"}})
          ],
          Activity
        )

      assert stopped["doing"] == []

      parked =
        View.fold(
          [
            event("run.started", run()),
            event("run.interrupted", %{"interrupts" => [%{"id" => "model"}]}),
            event("agent.stopped", %{"agent" => %{"id" => "agt_1"}}),
            event("agent.started", %{"status" => "parked"})
          ],
          Activity
        )

      assert [%{"interrupts" => [%{"id" => "model"}]}] = parked["doing"]
    end

    test "keeps its time when nothing it does changes" do
      activity = View.fold([event("step.started", %{"step" => %{"name" => "plan"}})], Activity)

      delta = event("message.delta", %{}, "later")
      assert Activity.handle_event(delta, activity) == activity
    end
  end

  describe "timeline" do
    test "starts again where the conversation was cleared, and says so" do
      timeline =
        View.fold(
          [
            event("run.started", run()),
            event("run.completed", run()),
            event("conversation.cleared", %{"messages_before" => 2})
          ],
          Timeline
        )

      assert Timeline.items(timeline) == []
      assert Timeline.list_touched(timeline) == :reset
      assert Timeline.current_run(timeline) == nil
    end

    test "names the latest run, whether it goes on, and the calls it waits on" do
      timeline = View.fold([event("run.started", run())], Timeline)

      assert %{id: "run-" <> @run} = Timeline.current_run(timeline)
      assert Timeline.item(timeline, "run-" <> @run) == Timeline.current_run(timeline)
      assert Timeline.running?(timeline)

      timeline =
        "run.interrupted"
        |> event(%{"interrupts" => [%{"id" => "a"}]})
        |> Timeline.handle_event(timeline)

      refute Timeline.running?(timeline)
      assert Timeline.interrupts(timeline) == [%{"id" => "a"}]
    end

    test "records who answered each call that waited, and how, after the run goes on" do
      waiting = fn id -> %{"id" => id, "tool_call_id" => id, "name" => "search"} end

      timeline =
        View.fold(
          [
            event("run.started", run()),
            event("tool_call.started", tool("a")),
            event("tool_call.started", tool("b")),
            event("run.interrupted", %{"interrupts" => [waiting.("a"), waiting.("b")]}),
            event("run.resumed", run()),
            event("interrupt.resolved", %{
              "interrupt" => %{"id" => "a", "tool_call_id" => "a"},
              "decision" => "approved",
              "resolved_by" => %{"id" => "user_1", "name" => "Ada"},
              "note" => "Only this once."
            }),
            event("interrupt.resolved", %{
              "interrupt" => %{"id" => "b", "tool_call_id" => "b"},
              "decision" => "expired",
              "reason" => "Nobody answered."
            }),
            event("interrupt.resolved", %{
              "interrupt" => %{"id" => "budget"},
              "decision" => "rejected"
            })
          ],
          Timeline
        )

      assert [%{interrupts: [], steps: steps}] = Timeline.items(timeline)

      assert [
               %{type: :tool, id: "tool-a"},
               %{type: :tool, id: "tool-b"},
               %{
                 type: :decision,
                 id: "decision-a",
                 decision: :approved,
                 name: "search",
                 by: %{"id" => "user_1", "name" => "Ada"},
                 note: "Only this once.",
                 reason: nil
               },
               %{
                 type: :decision,
                 decision: :expired,
                 name: "search",
                 by: nil,
                 reason: "Nobody answered."
               },
               %{type: :decision, id: "decision-budget", decision: :rejected, name: nil}
             ] = steps
    end

    test "folds what delegates say and do into a step of each, not the agent's answer" do
      main = "b7ad6b7169203331"

      on_span = fn event, span ->
        event
        |> Map.put("traceparent", "00-#{@run}-#{span}-01")
        |> Map.put("parentspanid", main)
      end

      inside = fn event, span, parent ->
        event
        |> Map.put("traceparent", "00-#{@run}-#{span}-01")
        |> Map.put("parentspanid", parent)
      end

      spec = "a000000000000001"
      adoption = "b000000000000001"

      started = fn prompt, name, span ->
        "subagent.started"
        |> event(%{"prompt" => prompt, "agent" => %{"name" => name}})
        |> on_span.(span)
      end

      timeline =
        View.fold(
          [
            event("run.started", run()),
            event("tool_call.started", tool("c1")),
            started.("Find the spec", "spec", spec),
            started.("Find adopters", "adoption", adoption),
            inside.(
              event("message.delta", %{"message" => %{"id" => "d"}, "delta" => "Hmm"}),
              "c000000000000001",
              spec
            ),
            inside.(
              event("tool_call.started", tool("d1")),
              "c000000000000002",
              "c000000000000001"
            ),
            on_span.(event("subagent.progress", %{"tool_calls" => 1}), spec),
            on_span.(
              event("subagent.completed", %{
                "message" => %{"parts" => [%{"type" => "text", "content" => "Component model."}]},
                "tool_calls" => 2,
                "cost" => %{"micro_usd" => 1_200}
              }),
              spec
            ),
            on_span.(
              event("subagent.failed", %{"error" => %{"message" => "timed out"}}),
              adoption
            ),
            event("tool_call.completed", Map.put(tool("c1"), "status", "ok")),
            event("evaluation.completed", %{"cost" => %{"micro_usd" => 300}}),
            event("message.completed", %{
              "message" => %{
                "id" => "m",
                "parts" => [%{"type" => "text", "content" => "Found it."}]
              },
              "cost" => %{"micro_usd" => 500}
            }),
            event("run.completed", run())
          ],
          Timeline
        )

      assert [run] = Timeline.items(timeline)

      assert [
               %{type: :tool, id: "tool-c1", status: :ok},
               %{
                 type: :subagent,
                 name: "spec",
                 prompt: "Find the spec",
                 status: :ok,
                 tools: 2,
                 answer: "Component model."
               },
               %{type: :subagent, name: "adoption", status: :error, error: "timed out", tools: 0},
               %{type: :text, text: "Found it."}
             ] = run.steps

      assert run.cost_micro_usd == 2_000
    end

    test "reads a run's thinking, answer and tool calls in order" do
      timeline =
        View.fold(
          [
            event("message.created", %{
              "message" => %{
                "id" => "msg_1",
                "role" => "user",
                "parts" => [%{"type" => "text", "content" => "Hi"}]
              },
              "sender" => %{"id" => "u1", "name" => "Ada"}
            }),
            event("run.started", run()),
            event("message.started", %{"request" => %{"model" => "haiku"}}),
            event("reasoning.delta", %{"message" => %{"id" => "m"}, "delta" => "Hm"}),
            event("message.delta", %{"message" => %{"id" => "m"}, "delta" => "Lo"}),
            event("tool_call.started", tool("a", %{"arguments" => %{"q" => "x"}})),
            event(
              "tool_call.completed",
              Map.merge(tool("a", %{"result" => "y"}), %{"status" => "ok"})
            ),
            event(
              "tool_call.completed",
              Map.merge(tool("b"), %{"status" => "error", "error" => %{"message" => "no"}})
            ),
            event("tool_call.denied", Map.put(tool("c"), "reason", "not allowed")),
            event(
              "tool_call.completed",
              Map.merge(tool("c"), %{"status" => "error", "error" => %{"message" => "refused"}})
            ),
            event("message.completed", %{
              "message" => %{"id" => "m", "parts" => [%{"type" => "text", "content" => "Hello"}]},
              "cost" => %{"micro_usd" => 7}
            }),
            event("run.completed", run())
          ],
          Timeline
        )

      assert [%{kind: :user, text: "Hi", sender: "Ada"}, run] = Timeline.items(timeline)
      assert %{status: :completed, model: "haiku", cost_micro_usd: 7, finished_at: @at} = run

      assert [
               %{type: :thinking, text: "Hm", live: false},
               %{type: :text, text: "Hello", live: false},
               %{type: :tool, status: :ok, result: "y", arguments: %{"q" => "x"}},
               %{type: :tool, status: :error, error: "no"},
               %{type: :tool, status: :denied, error: "not allowed"}
             ] = run.steps

      assert Timeline.list_touched(timeline) == ["run-" <> @run]
    end

    test "gives the newest items a page at a time, and says whether older ones remain" do
      timeline =
        View.fold(
          for id <- ~w(msg_1 msg_2 msg_3 msg_4 msg_5) do
            event("message.created", %{
              "message" => %{
                "id" => id,
                "role" => "user",
                "parts" => [%{"type" => "text", "content" => id}]
              }
            })
          end,
          Timeline
        )

      assert {newest, true} = Timeline.page(timeline, limit: 2)
      assert Enum.map(newest, & &1.text) == ~w(msg_4 msg_5)

      oldest = hd(newest).id
      assert {older, true} = Timeline.page(timeline, limit: 2, before: oldest)
      assert Enum.map(older, & &1.text) == ~w(msg_2 msg_3)

      second = hd(older).id
      assert {first, false} = Timeline.page(timeline, limit: 2, before: second)
      assert Enum.map(first, & &1.text) == ~w(msg_1)

      assert {every, false} = Timeline.page(timeline, [])
      assert every == Timeline.items(timeline)
      assert Timeline.page(timeline, limit: 2, before: "gone") == {[], false}
    end

    test "takes only the newest events a page needs, with a run's end that came after newer items" do
      a = String.duplicate("a", 32)
      b = String.duplicate("b", 32)

      said = fn id ->
        event("message.created", %{
          "message" => %{
            "id" => id,
            "role" => "user",
            "parts" => [%{"type" => "text", "content" => id}]
          }
        })
      end

      ran = fn type, id ->
        "run.#{type}"
        |> event(%{"run" => %{"id" => id}})
        |> Map.put("traceparent", "00-#{id}-b7ad6b7169203331-01")
      end

      newest_first =
        Enum.reverse([
          said.("m1"),
          ran.("started", a),
          said.("m2"),
          ran.("completed", a),
          said.("m3"),
          ran.("started", b),
          ran.("completed", b)
        ])

      taken = Timeline.take_page(newest_first, limit: 2)
      assert [%{"data" => %{"message" => %{"id" => "m2"}}}, _, _, _, _] = taken

      assert {[%{id: "msg-m3"}, %{id: "run-" <> ^b}], true} =
               taken
               |> View.fold(Timeline)
               |> Timeline.page(limit: 2)

      before = [limit: 2, before: "msg-m3"]

      assert {[%{id: "run-" <> ^a, status: :completed}, %{id: "msg-m2"}], true} =
               newest_first
               |> Timeline.take_page(before)
               |> View.fold(Timeline)
               |> Timeline.page(before)

      through = [limit: 1, through: "run-" <> a]

      assert {[%{id: "run-" <> ^a, status: :completed}], true} =
               newest_first
               |> Timeline.take_page(through)
               |> View.fold(Timeline)
               |> Timeline.page(through)

      assert {[%{id: "msg-m1"}, %{id: "run-" <> ^a}], false} =
               newest_first
               |> Timeline.take_page(limit: 2, through: "run-" <> a)
               |> View.fold(Timeline)
               |> Timeline.page(limit: 2, through: "run-" <> a)

      cleared =
        Enum.reverse([said.("m1"), event("conversation.cleared", %{}), said.("m2")])

      assert {[%{id: "msg-m2"}], false} =
               cleared
               |> Timeline.take_page(limit: 5)
               |> View.fold(Timeline)
               |> Timeline.page(limit: 5)

      assert Timeline.take_page(newest_first, []) == Enum.reverse(newest_first)
    end

    test "keeps the items that both :before and :through allow, in take_page/2 and page/2 alike" do
      newest_first =
        ~w(m1 m2 m3 m4 m5)
        |> Enum.map(fn id ->
          event("message.created", %{
            "message" => %{
              "id" => id,
              "role" => "user",
              "parts" => [%{"type" => "text", "content" => id}]
            }
          })
        end)
        |> Enum.reverse()

      read = fn opts ->
        {items, more} =
          newest_first
          |> Timeline.take_page(opts)
          |> View.fold(Timeline)
          |> Timeline.page(opts)

        {Enum.map(items, & &1.text), more}
      end

      assert read.(limit: 2) == {~w(m4 m5), true}
      assert read.(limit: 2, before: "msg-m4") == {~w(m2 m3), true}
      assert read.(limit: 2, through: "msg-m4") == {~w(m3 m4), true}
      assert read.(limit: 2, before: "msg-m4", through: "msg-m5") == {~w(m2 m3), true}
      assert read.(limit: 2, before: "msg-m5", through: "msg-m3") == {~w(m2 m3), true}
      assert read.(limit: 2, before: "msg-m3", through: "msg-m3") == {~w(m1 m2), false}
      assert read.(before: "msg-m4", through: "msg-m2") == {~w(m1 m2), false}
      assert read.(limit: 2, before: "gone", through: "msg-m3") == {[], false}
    end

    test "waits on a person, and runs on once they answer" do
      timeline =
        View.fold(
          [
            event("run.started", run()),
            event("run.interrupted", %{"interrupts" => [%{"id" => "a"}, %{"id" => "b"}]}),
            event("interrupt.resolved", %{"interrupt" => %{"id" => "a"}, "decision" => "approved"}),
            event("interrupt.resolved", %{"interrupt" => %{"id" => "z"}, "decision" => "approved"})
          ],
          Timeline
        )

      assert [%{status: :waiting, interrupts: [%{"id" => "b"}]}] = Timeline.items(timeline)

      timeline =
        "run.resumed"
        |> event(%{})
        |> Timeline.handle_event(timeline)

      assert [%{status: :running, interrupts: []}] = Timeline.items(timeline)
    end

    test "says why a run failed, briefly" do
      long = String.duplicate("x", 400)

      timeline =
        View.fold(
          [
            event("run.started", run()),
            event("message.delta", %{"message" => %{"id" => "m"}, "delta" => "Lo"}),
            event("message.completed", %{
              "message" => %{"id" => "m", "parts" => []},
              "error" => %{"type" => "timeout"}
            }),
            event("run.failed", %{"error" => %{"message" => long}}),
            Map.delete(event("tool_call.started", tool("x")), "traceparent"),
            %{"type" => "not an event"}
          ],
          Timeline
        )

      assert [%{status: :failed, error: error, steps: [%{text: "Lo", live: false}]}] =
               Timeline.items(timeline)

      assert String.length(error) == 301
      assert Timeline.list_touched(timeline) == []
    end
  end

  describe "runs" do
    test "sums each run, and says who started it" do
      runs =
        View.fold(
          [
            event("message.created", %{
              "message" => %{"id" => "msg_1"},
              "sender" => %{"id" => "u1", "name" => "Ada"}
            }),
            event("run.started", run(), "2026-10-22T09:00:00Z"),
            event("message.started", %{"request" => %{"model" => "haiku"}}),
            event("message.completed", %{
              "usage" => %{"input_tokens" => 10, "output_tokens" => 5},
              "cost" => %{"micro_usd" => 3}
            }),
            event("tool_call.started", tool("a")),
            event("tool_call.completed", Map.put(tool("a"), "status", "error")),
            event(
              "tool_call.completed",
              Map.merge(tool("a"), %{"status" => "error", "replayed" => true})
            ),
            event("tool_call.denied", tool("b")),
            event("run.interrupted", %{}),
            event("run.resumed", %{}),
            event("run.failed", %{"error" => %{"message" => "boom"}}, "2026-10-22T09:00:02Z"),
            %{"not" => "an event"}
          ],
          Runs
        )

      assert [run] = Runs.runs(runs)

      assert %{
               source: "Ada",
               model: "haiku",
               status: :failed,
               error: "boom",
               tool_calls: 1,
               tool_errors: 2,
               input_tokens: 10,
               output_tokens: 5,
               cost_micro_usd: 3
             } = run

      assert Runs.duration_ms(run) == 2_000

      assert Runs.totals(runs) == %{
               runs: 1,
               failed: 1,
               tool_calls: 1,
               input_tokens: 10,
               output_tokens: 5,
               cost_micro_usd: 3,
               last_at: "2026-10-22T09:00:00Z"
             }
    end

    test "says which trigger started a run, and keeps a trigger's runs alone" do
      runs =
        View.fold(
          [
            event("run.started", %{"run" => %{"id" => @run, "triggers" => ["daily"]}}),
            event("run.completed", %{})
          ],
          Runs
        )

      assert [%{triggers: ["daily"]}] = Runs.runs(runs)
      daily = Runs.keep_trigger(runs, "daily")
      hourly = Runs.keep_trigger(runs, "hourly")

      assert %{runs: 1} = Runs.totals(daily)
      assert %{runs: 0} = Runs.totals(hourly)
      assert [] = Runs.runs(hourly)
    end

    test "counts what a run's subagents did and spent as the run's" do
      runs =
        View.fold(
          [
            event("run.started", run()),
            event("message.completed", %{"cost" => %{"micro_usd" => 3}}),
            event("subagent.progress", %{"tool_calls" => 1}),
            event("subagent.completed", %{
              "tool_calls" => 2,
              "usage" => %{"input_tokens" => 40, "output_tokens" => 8},
              "cost" => %{"micro_usd" => 20}
            }),
            event("subagent.failed", %{"tool_calls" => 1, "cost" => nil}),
            event("evaluation.completed", %{
              "usage" => %{"input_tokens" => 5, "output_tokens" => 1},
              "cost" => %{"micro_usd" => 2}
            }),
            event("run.completed", %{})
          ],
          Runs
        )

      assert [%{tool_calls: 3, input_tokens: 45, output_tokens: 9, cost_micro_usd: 25}] =
               Runs.runs(runs)
    end

    test "keeps each run's events where asked, and adds totals up" do
      events = [event("run.started", run()), event("tool_call.started", tool("a"))]

      with_events = View.fold(events, Runs, events: true)
      assert [%{events: ^events}] = Runs.runs(with_events)

      folded = View.fold(events, Runs)
      first = hd(Runs.runs(folded))
      refute Map.has_key?(first, :events)

      totals = Runs.totals(folded)

      none =
        []
        |> Runs.init()
        |> Runs.totals()

      assert Runs.sum([totals, totals, none]) == %{
               runs: 2,
               failed: 0,
               tool_calls: 2,
               input_tokens: 0,
               output_tokens: 0,
               cost_micro_usd: 0,
               last_at: @at
             }
    end

    test "has nothing to say before a run, or of a run going on" do
      runs = View.fold([event("message.delta", %{}), event("run.started", run())], Runs)

      assert [%{status: :running} = run] = Runs.runs(runs)
      assert Runs.duration_ms(run) == nil

      empty = Runs.init([])

      assert Runs.totals(empty) == %{
               runs: 0,
               failed: 0,
               tool_calls: 0,
               input_tokens: 0,
               output_tokens: 0,
               cost_micro_usd: 0,
               last_at: nil
             }
    end
  end

  describe "an update in the heads table" do
    setup context do
      table = :"heads #{context.test}"
      start_supervised!({Heads, %{heads: table}})
      %{table: table}
    end

    test "applies again when another update came in between", %{table: table} do
      interleaved = fn count ->
        if count == 0, do: Heads.update(table, :key, initial: 0, with: &(&1 + 10))
        count + 1
      end

      assert Heads.update(table, :key, initial: 0, with: interleaved) == {10, 11}
      assert Heads.update(table, :key, initial: 0, with: &(&1 * 2)) == {11, 22}
    end
  end
end

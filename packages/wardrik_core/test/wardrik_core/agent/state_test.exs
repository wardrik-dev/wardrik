defmodule WardrikCore.Agent.StateTest do
  use ExUnit.Case, async: true

  alias WardrikCore.Agent.State

  describe "new/1" do
    test "creates a new state struct with the given options" do
      opts = [agent_id: "agent_1", model: "moonshotai:kimi-k3", state: :idle]
      state = State.new(opts)

      assert %State{} = state
      assert state.agent_id == "agent_1"
      assert state.model == "moonshotai:kimi-k3"
      assert state.state == :idle
    end

    test "raises an error if the model is not valid" do
      opts = [agent_id: "agent_1", model: "invalid-model", state: :idle]

      assert_raise ArgumentError, fn ->
        State.new(opts)
      end
    end

    test "takes the name of one of its context's endpoints as its model" do
      endpoint = [model: "openai:gpt-4o-mini", base_url: "http://localhost:9931/v1"]
      context = Wardrik.Context.new(agent_id: "agent_1", endpoints: %{"local" => endpoint})

      state = State.new(agent_id: "agent_1", model: "local", context: context)

      assert state.model == "local"
    end
  end

  describe "canonical_endpoints!/1" do
    test "names each endpoint by string and checks its model and base_url" do
      endpoints = %{local: [model: "openai:gpt-4o-mini", base_url: "http://localhost:9931/v1"]}

      assert %{"local" => [model: "openai:gpt-4o-mini", base_url: "http://localhost:9931/v1"]} =
               State.canonical_endpoints!(endpoints)

      assert_raise NimbleOptions.ValidationError, fn ->
        State.canonical_endpoints!(%{"local" => [model: "openai:gpt-4o-mini"]})
      end

      assert_raise ArgumentError, fn ->
        State.canonical_endpoints!(%{"local" => [model: "unnamed", base_url: "http://x/v1"]})
      end
    end
  end

  describe "dump/1 and load/1" do
    alias ReqLLM.Message.ContentPart
    alias Wardrik.ToolCall
    alias WardrikCore.Test.NeedsApproval
    alias WardrikCore.Test.ParkTools

    setup do
      context = Wardrik.Context.new(agent_id: "agent_1", middleware: [ParkTools])

      state = State.new(agent_id: "agent_1", model: "moonshotai:kimi-k3", context: context)
      %{state: state}
    end

    defp keep(state, settings \\ [middleware: [ParkTools]]) do
      state
      |> State.dump()
      |> JSON.encode!()
      |> JSON.decode!()
      |> State.load()
      |> State.configure(settings)
    end

    defp ask(text), do: ReqLLM.Context.user(text, %{id: "msg_" <> text})

    defp running(state), do: %{state | state: :running, task: Task.async(fn -> :ok end)}

    test "keeps the state as JSON, without how the agent is configured", %{state: state} do
      state = put_in(state.context.instructions, "Be brief.")
      dumped = State.dump(state)

      encoded = JSON.encode!(dumped)
      assert JSON.decode!(encoded) == dumped
      assert dumped["model"] == "moonshotai:kimi-k3"
      refute JSON.encode!(dumped) =~ "Be brief."

      loaded = State.load(dumped)
      assert loaded.context == nil
      refute State.ready?(loaded)

      configured = State.configure(loaded, instructions: "Be brief.", middleware: [ParkTools])
      assert State.ready?(configured)
      assert configured.context.instructions == "Be brief."
    end

    test "a run that ran no calls yet comes back due under its span, with the rest queued",
         %{state: state} do
      span = WardrikCore.Span.root()

      state =
        state
        |> running()
        |> Map.merge(%{in_flight: [ask("taken")], pending_messages: [ask("queued")]})

      context = %{state.context | messages: [ask("taken")], span: span}
      state = State.put_checkpoint(state, WardrikCore.Turn.checkpoint(context, [], 10))

      assert %State{
               state: :due,
               in_flight: [%{metadata: %{id: "msg_taken"}}],
               pending_messages: [%{metadata: %{id: "msg_queued"}}],
               checkpoint: %{history: 1, added: [], calls: [], rounds: 10, span: ^span}
             } = keep(state)
    end

    test "a parked turn round trips, with what its calls answered as the model saw it",
         %{state: state} do
      parked = %{
        reason:
          {:tool_calls,
           [
             {%ToolCall{id: "1", name: "pay", arguments: %{"usd" => 5}},
              {:park, %NeedsApproval{}}},
             {%ToolCall{id: "2", name: "look"}, {:ok, %{found: [:it]}}},
             {%ToolCall{id: "3", name: "fail"}, {:error, {:exit, :timeout}}}
           ]},
        at: ~U[2026-12-10 09:00:00.000000Z],
        history: 1,
        added: [],
        metadata: %{},
        span: WardrikCore.Span.root(),
        measurements: %{usd: 0.25}
      }

      state = %{state | state: :waiting, parked: parked, in_flight: [ask("pay")]}

      assert %State{state: :waiting, parked: loaded, started_at: started_at} = keep(state)
      assert is_integer(started_at)

      assert loaded.reason ==
               {:tool_calls,
                [
                  {%ToolCall{id: "1", name: "pay", arguments: %{"usd" => 5}},
                   {:park, %NeedsApproval{}}},
                  {%ToolCall{id: "2", name: "look"}, {:ok, %{"found" => ["it"]}}},
                  {%ToolCall{id: "3", name: "fail"},
                   {:error, "The call ran out of time, so it was stopped."}}
                ]}

      assert %{parked | reason: loaded.reason} == loaded
    end

    test "a checkpoint kept before this release has no saved results", %{state: state} do
      checkpoint = %{
        history: 0,
        added: [],
        calls: [%ToolCall{id: "1", name: "pay", arguments: %{}}],
        results: %{},
        rounds: 3,
        metadata: %{},
        private: %{},
        span: nil,
        measurements: %{}
      }

      {_results, json} =
        %{running(state) | checkpoint: checkpoint}
        |> State.dump()
        |> pop_in(["checkpoint", "results"])

      loaded =
        json
        |> State.load()
        |> State.configure([])

      assert %State{state: :due, checkpoint: ^checkpoint} = loaded
    end

    defp resume_parked(state) do
      parked = %{
        reason:
          {:tool_calls,
           [
             {%ToolCall{id: "1", name: "pay", arguments: %{}}, {:park, %NeedsApproval{}}},
             {%ToolCall{id: "2", name: "pay", arguments: %{}}, {:park, %NeedsApproval{}}}
           ]},
        at: ~U[2026-12-10 09:00:00.000000Z],
        history: 0,
        added: [],
        metadata: %{},
        span: WardrikCore.Span.root(),
        measurements: %{usd: 0.25}
      }

      State.reopen_turn(%{state | state: :waiting, parked: parked})
    end

    test "a turn lost as a person answers waits on the same calls", %{state: state} do
      assert %State{state: :due, parked: nil, checkpoint: checkpoint} =
               state
               |> resume_parked()
               |> keep()

      assert [%{id: "1"}, %{id: "2"}] = checkpoint.calls
      assert %{"1" => {:park, %NeedsApproval{}}, "2" => {:park, _reason}} = checkpoint.results
    end

    test "a resumed turn that is lost while a call runs asks whether to run it again", %{
      state: state
    } do
      state =
        state
        |> resume_parked()
        |> State.note_running("1", :ask)

      assert %State{state: :due, checkpoint: %{results: results}} = keep(state)
      assert %{"1" => {:park, :in_doubt}, "2" => {:park, %NeedsApproval{}}} = results

      assert {:tool_calls, [{%{id: "1"}, {:park, :in_doubt}}, {%{id: "2"}, {:park, _reason}}]} =
               State.find_reason(state)
    end

    test "a resumed turn that is lost while a repeatable call runs has it to run again", %{
      state: state
    } do
      state =
        state
        |> resume_parked()
        |> State.note_running("1", :repeat)

      assert %State{state: :due, checkpoint: checkpoint} = keep(state)
      refute is_map_key(checkpoint.results, "1")
    end

    test "a resumed turn that is lost after its last call finished waits on nobody", %{
      state: state
    } do
      state =
        state
        |> resume_parked()
        |> State.put_result("2", {:ok, "paid"}, %{usd: 0.5})
        |> State.put_result("1", {:error, "declined"}, %{})

      assert State.find_reason(state) == nil
      assert %State{state: :due, parked: nil, checkpoint: checkpoint} = keep(state)
      assert %{"1" => {:error, "declined"}, "2" => {:ok, "paid"}} = checkpoint.results
      assert checkpoint.measurements == %{usd: 0.75}
    end

    test "a turn lost as a person answers its model call takes its step again", %{state: state} do
      parked = %{
        reason: %NeedsApproval{},
        at: ~U[2026-12-10 09:00:00.000000Z],
        history: 0,
        added: [],
        metadata: %{},
        span: nil,
        measurements: %{}
      }

      state =
        State.reopen_turn(%{state | state: :waiting, parked: parked, in_flight: [ask("taken")]})

      assert State.find_reason(state) == %NeedsApproval{}

      assert %State{
               state: :due,
               in_flight: [%{metadata: %{id: "msg_taken"}}],
               checkpoint: %{calls: [], results: %{}}
             } = keep(state)
    end

    test "a turn that checkpointed a batch comes back due to recover it", %{state: state} do
      checkpoint = %{
        history: 0,
        added: [ask("asked")],
        calls: [%ToolCall{id: "1", name: "look", arguments: %{}}],
        results: %{"1" => {:ok, %{"found" => ["it"]}}},
        rounds: :infinity,
        metadata: %{},
        private: %{},
        span: WardrikCore.Span.root(),
        measurements: %{}
      }

      assert %State{state: :due, checkpoint: ^checkpoint} =
               keep(%{running(state) | checkpoint: checkpoint})
    end

    test "keeps a state whose model no longer resolves", %{state: state} do
      assert %State{model: "gone:model"} = keep(%{state | model: "gone:model"})
    end

    test "keeps what it can't read as it was, and says why", %{state: state} do
      parked = %{
        reason: %NeedsApproval{},
        at: ~U[2026-12-10 09:00:00.000000Z],
        history: 0,
        added: [],
        metadata: %{},
        span: nil,
        measurements: %{}
      }

      dumped = State.dump(%{state | state: :waiting, parked: parked})

      unread =
        dumped
        |> State.load()
        |> State.configure(middleware: [])

      refute State.ready?(unread)
      assert State.unreadable(unread) =~ "test_needs_approval"
      assert State.dump(unread) == dumped
    end

    test "keeps a state it can't read as it was, whatever it holds", %{state: state} do
      dumped = State.dump(%{state | pending_messages: [ask("queued")]})
      [message] = dumped["pending"]

      broken = [
        %{dumped | "state" => "dancing"},
        %{dumped | "pending" => [%{message | "parts" => [%{"type" => "hologram"}]}]},
        %{dumped | "pending" => [%{message | "metadata" => %{"sent_at" => "yesterday"}}]},
        %{
          dumped
          | "pending" => [
              %{
                message
                | "parts" => [
                    %{"type" => "blob", "modality" => "image", "data" => %{"$bytes" => "%%"}}
                  ]
              }
            ]
        },
        %{dumped | "pending" => "none"},
        Map.delete(dumped, "agent_id"),
        "not a state"
      ]

      for json <- broken do
        loaded =
          json
          |> State.load()
          |> State.configure(middleware: [ParkTools])

        assert State.unreadable(loaded), "read #{inspect(json)}"
        assert State.dump(loaded) == json
      end
    end

    test "can't read what two formats both claim", %{state: state} do
      dumped = State.dump(state)

      loaded =
        dumped
        |> State.load()
        |> State.configure(middleware: [ParkTools, WardrikCore.Test.Twin])

      assert State.unreadable(loaded) =~ "test_needs_approval"
    end

    test "keeps messages as the model is sent them" do
      principal = %Wardrik.Principal{id: "user:maria", attributes: %{"team" => "ops"}}

      messages = [
        ReqLLM.Context.user("hi", %{
          id: "msg_1",
          sent_at: ~U[2026-11-13 12:00:00Z],
          principal: principal,
          labels: ["outside"],
          context: "On the MCP servers page.",
          notes: %{"today" => "Today is Friday."}
        }),
        %ReqLLM.Message{
          role: :assistant,
          content: [
            %ContentPart{type: :thinking, text: "Hmm.", metadata: %{thought_signature: "sig=="}},
            %ContentPart{type: :text, text: "Looking."},
            %ContentPart{type: :image, data: <<137, 80, 78, 71, 0, 255>>, media_type: "image/png"}
          ],
          tool_calls: [ReqLLM.ToolCall.new("call_1", "look", ~s({"q":"x"}))],
          reasoning_details: [
            %ReqLLM.Message.ReasoningDetails{text: "Hmm.", signature: "s", provider: :anthropic}
          ],
          metadata: %{provider: :anthropic}
        },
        ReqLLM.Context.tool_result("call_1", "look", "found")
      ]

      json =
        messages
        |> WardrikCore.Stored.Message.dump()
        |> JSON.encode!()
        |> JSON.decode!()

      assert WardrikCore.Stored.Message.load_messages(json) == messages
      assert [%{"metadata" => %{"context" => "On the MCP servers page."}} | _rest] = json
    end

    test "keeps what a tool answered as JSON, so a later release can load it" do
      note_key = :"not_found_note_#{System.unique_integer([:positive])}"
      output = %{:not_found => ["a.txt"], note_key => "Nothing named a.txt."}
      message = ReqLLM.Context.tool_result("call_1", "look", output)

      json =
        [message]
        |> WardrikCore.Stored.Message.dump()
        |> JSON.encode!()

      refute json =~ "$atom"

      [loaded] =
        json
        |> JSON.decode!()
        |> WardrikCore.Stored.Message.load_messages()

      assert loaded.content == message.content

      assert loaded.metadata.tool_output == %{
               "not_found" => ["a.txt"],
               Atom.to_string(note_key) => "Nothing named a.txt."
             }
    end

    test "loads what a tool answered as an earlier release stored it, with atoms it doesn't have" do
      note_key = "not_found_note_never_made_#{System.unique_integer([:positive])}"

      json = [
        %{
          "role" => "tool",
          "name" => "look",
          "tool_call_id" => "call_1",
          "parts" => [%{"type" => "text", "content" => ~s({"not_found":["a.txt"]})}],
          "metadata" => %{
            "other" => %{
              "$atom_keys" => %{
                "provider" => %{"$atom" => "anthropic"},
                "tool_output" => %{
                  "$atom_keys" => %{"not_found" => ["a.txt"], note_key => "Nothing."}
                }
              }
            }
          }
        }
      ]

      [loaded] = WardrikCore.Stored.Message.load_messages(json)

      assert loaded.metadata == %{
               provider: :anthropic,
               tool_output: %{"not_found" => ["a.txt"], note_key => "Nothing."}
             }
    end
  end

  describe "a turn's messages" do
    alias ReqLLM.Message.ReasoningDetails

    setup do
      context = Wardrik.Context.new(agent_id: "agent_1")

      state =
        [agent_id: "agent_1", model: "moonshotai:kimi-k3", context: context]
        |> State.new()
        |> Map.merge(%{messages: [message("a", nil)], in_flight: [message("b", nil)]})

      %{state: state, context: context}
    end

    defp checkpoint(messages),
      do: %{
        messages: messages,
        calls: [],
        rounds: 25,
        metadata: %{},
        private: %{},
        span: nil,
        measurements: %{}
      }

    defp thinking(text),
      do: %{
        ReqLLM.Context.assistant(text)
        | reasoning_details: [%ReasoningDetails{text: "Thinking about " <> text}]
      }

    test "a checkpoint keeps only the messages the agent doesn't hold", %{state: state} do
      added = [thinking("c")]
      messages = state.messages ++ state.in_flight ++ added

      state = State.put_checkpoint(state, checkpoint(messages))

      assert %{history: 2, added: ^added} = state.checkpoint
      refute Map.has_key?(state.checkpoint, :messages)
      assert State.join_messages(state, state.checkpoint) == messages
    end

    test "a checkpoint after compaction keeps the messages that compaction wrote",
         %{state: state} do
      summary = message("summary", nil)
      messages = [summary | state.in_flight] ++ [thinking("c")]

      state = State.put_checkpoint(state, checkpoint(messages))

      assert %{history: 0, added: ^messages} = state.checkpoint
      assert State.join_messages(state, state.checkpoint) == messages
    end

    test "a parked turn keeps only the messages the agent doesn't hold",
         %{state: state, context: context} do
      messages = state.messages ++ state.in_flight ++ [thinking("c")]
      context = %{context | messages: messages}

      state = State.finish_turn(state, {:park, :in_doubt, context})

      assert %{history: 2, added: [%{reasoning_details: [_]}]} = state.parked
      assert State.join_messages(state, state.parked) == messages
    end

    test "a finished turn's messages lose their reasoning", %{state: state, context: context} do
      context = %{context | messages: [thinking("c")]}

      assert %State{messages: [%{reasoning_details: nil}]} =
               State.finish_turn(state, {:ok, context})
    end

    test "with keep_reasoning, a finished turn keeps its reasoning",
         %{state: state, context: context} do
      context = %{context | messages: [thinking("c")]}
      state = State.configure(state, keep_reasoning: true)

      assert %State{keep_reasoning: true, messages: [%{reasoning_details: [_]}]} =
               State.finish_turn(state, {:ok, context})
    end

    test "a checkpoint and a parked turn kept before this release read as the whole turn" do
      turn = [ReqLLM.Context.user("hi")]
      dumped = WardrikCore.Stored.Message.dump(turn)

      json = %{
        "agent_id" => "agent_1",
        "model" => "moonshotai:kimi-k3",
        "state" => "waiting",
        "messages" => [],
        "pending" => [],
        "in_flight" => [],
        "private" => %{},
        "checkpoint" => %{
          "messages" => dumped,
          "calls" => [],
          "rounds" => 25,
          "private" => %{},
          "span" => nil,
          "measurements" => %{}
        },
        "parked" => %{
          "reason" => %{"type" => "in_doubt"},
          "at" => "2026-12-10T09:00:00Z",
          "messages" => dumped,
          "span" => nil,
          "measurements" => %{}
        }
      }

      loaded =
        json
        |> State.load()
        |> State.configure([])

      assert %{history: 0, added: [%{role: :user}]} = loaded.checkpoint
      assert %{history: 0, added: [%{role: :user}]} = loaded.parked
    end

    test "a stored message's streamed reasoning is joined as it's read" do
      pieces = for word <- ["Look", " in", " Drive"], do: %ReasoningDetails{text: word}
      message = %{ReqLLM.Context.assistant("Done.") | reasoning_details: pieces}

      [loaded] =
        [message]
        |> WardrikCore.Stored.Message.dump()
        |> JSON.encode!()
        |> JSON.decode!()
        |> WardrikCore.Stored.Message.load_messages()

      assert [%ReasoningDetails{text: "Look in Drive"}] = loaded.reasoning_details
    end
  end

  describe "next_batch/1" do
    test "takes the messages in a row from one principal" do
      maria = message("a", "user:maria")
      again = message("b", "user:maria")
      jon = message("c", "user:jon")
      later = message("d", "user:maria")

      assert {[^maria, ^again], [^jon, ^later]} = State.next_batch([maria, again, jon, later])
    end

    test "keeps messages no one signed together" do
      assert {[_, _], []} = State.next_batch([message("a", nil), message("b", nil)])
    end
  end

  defp message(text, nil), do: ReqLLM.Context.user(text, %{})

  defp message(text, id),
    do: ReqLLM.Context.user(text, %{principal: %Wardrik.Principal{id: id}})
end

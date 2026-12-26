defmodule Wardrik.FunctionsTest do
  use ExUnit.Case, async: true

  import Wardrik.Test.LLM
  import Wardrik.Test.Wardrik

  describe "running" do
    setup :start_wardrik

    setup %{wardrik: wardrik, fake: fake} do
      Wardrik.Testing.Model.answer(fake, fn _request -> answer("Nothing.") end)
      event_log = Wardrik.events(wardrik)
      :ok = Wardrik.EventLog.subscribe(event_log, :all)
      start_agent(wardrik, "acme/triage")
      %{scope: owner(wardrik)}
    end

    test "runs the operation, and answers in structs", %{scope: scope} do
      assert {:ok, cursor} = Wardrik.Events.head(scope, agents: ["acme/triage"])

      assert {:ok, %Wardrik.Message{id: "msg_1", cursor: _cursor}} =
               Wardrik.Agent.ask(scope, "acme/triage", content: "Hi", id: "msg_1")

      until("wardrik.run.completed")

      assert {:ok,
              %Wardrik.Agent{id: "acme/triage", status: :idle, activity: %Wardrik.Activity{}}} =
               Wardrik.Agent.read(scope, "acme/triage")

      assert {:ok, [%Wardrik.Agent{id: "acme/triage", status: :idle}]} =
               Wardrik.Agents.list(scope)

      assert {:ok, []} = Wardrik.Interrupts.list(scope)
      assert {:ok, %Wardrik.Page{events: [], next: 0}} = Wardrik.Audit.list(scope, limit: 1)

      assert {:ok, %Wardrik.Timeline{items: [%{"kind" => "user"}, %{"kind" => "run"}]}} =
               Wardrik.Agent.timeline(scope, "acme/triage")

      assert {:ok, %Wardrik.Runs{runs: [%Wardrik.Run{status: :completed}]}} =
               Wardrik.Agent.runs(scope, "acme/triage")

      assert {:ok, stream} =
               Wardrik.Events.stream_list(scope,
                 agents: ["acme/triage"],
                 after: cursor,
                 types: ["wardrik.run.completed"]
               )

      assert [{%Wardrik.Event{type: "wardrik.run.completed", time: %DateTime{}}, _cursor}] =
               Enum.take(stream, 1)

      assert :ok = Wardrik.Agent.cancel(scope, "acme/triage")
      assert {:ok, %Wardrik.Message{}} = Wardrik.Agent.ask(scope, "acme/triage", "Hi again")
    end

    test "reads the audit in one direction at a time", %{scope: scope} do
      assert {:ok, %Wardrik.Page{events: []}} = Wardrik.Audit.list(scope, order: :newest)

      assert {:error, %Wardrik.Error{type: :invalid_request, message: after_newest}} =
               Wardrik.Audit.list(scope, order: :newest, starting_after: 1)

      assert after_newest =~ "Use ending_before."

      assert {:error, %Wardrik.Error{type: :invalid_request, message: before_oldest}} =
               Wardrik.Audit.list(scope, ending_before: 1)

      assert before_oldest =~ "set order to newest"
    end

    test "takes path parameters as arguments, never in input", %{scope: scope} do
      assert_raise ArgumentError, fn ->
        Wardrik.Agent.ask(scope, "acme/missing", content: "Hi", agent: "acme/triage")
      end

      assert_raise ArgumentError, fn ->
        Wardrik.Agent.read(scope, "acme/missing", agent: "acme/triage")
      end
    end
  end
end

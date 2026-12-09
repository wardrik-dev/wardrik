defmodule Wardrik.AskHandedOffTest do
  use ExUnit.Case, async: true

  import Wardrik.Test.LLM
  import Wardrik.Test.Wardrik

  alias Wardrik.Triggers.Target.Ask

  setup context do
    %{wardrik: wardrik, fake: fake} = start_wardrik(context)
    events = Wardrik.events(wardrik)
    :ok = Wardrik.EventLog.subscribe(events, :all)

    scope = owner(wardrik)
    definition = %{"agent" => "acme/inbox", "model" => "anthropic:claude-haiku-4-5"}
    run!(scope, "agent.define", definition)

    %{wardrik: wardrik, fake: fake}
  end

  test "asks the agent with the trigger's name and labels", %{wardrik: wardrik, fake: fake} do
    Wardrik.Testing.Model.answer(fake, fn _request -> answer("Read it.") end)

    ask = %Ask{
      agent: "acme/inbox",
      prompt: "A new post came in.",
      trigger: "feed",
      labels: ["outside"],
      overlap: :queue
    }

    assert :asked = Wardrik.ask_handed_off(wardrik.name, ask)

    created = until("wardrik.message.created")
    assert created["data"]["trigger"] == "feed"

    until("wardrik.run.completed")

    pid = Wardrik.Operations.Running.whereis(wardrik, {"acme/inbox", nil})
    [asked | _replies] = WardrikCore.history(pid)
    assert asked.metadata[:labels] == ["outside"]
  end

  test "returns :no_agent for an agent that isn't defined", %{wardrik: wardrik} do
    ask = %Ask{agent: "acme/nobody", prompt: "Hi.", trigger: "feed", overlap: :queue}

    assert :no_agent = Wardrik.ask_handed_off(wardrik.name, ask)
  end
end

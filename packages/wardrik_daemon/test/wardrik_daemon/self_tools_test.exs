defmodule WardrikDaemon.SelfToolsTest do
  use ExUnit.Case, async: true

  import WardrikDaemon.Test

  setup context do
    context = fake_model(dirs(context))

    write(context, "config.yaml", """
    org: acme
    http: {port: #{free_port()}}
    web: {enabled: false}
    #{context.models}
    defaults: {model: #{model()}}
    """)

    write(context, "policies/own.yaml", "allow: [self_trigger_set]\n")
    start_daemon(context)
  end

  defp calling(id, name, args) do
    message =
      ReqLLM.Context.assistant("",
        tool_calls: [ReqLLM.ToolCall.new(id, name, JSON.encode!(args))]
      )

    %ReqLLM.Response{id: "resp", model: "test", context: nil, message: message}
  end

  defp answer(text),
    do: %ReqLLM.Response{
      id: "resp",
      model: "test",
      context: nil,
      message: ReqLLM.Context.assistant(text)
    }

  test "an agent made through the API reads itself and sets its own trigger", context do
    daemon = %{wardrik: context.wardrik, store: context.daemon_store}

    input = %{
      "name" => "watch",
      "description" => "Watches.",
      "instructions" => "You watch.",
      "tools" => ["self/*"],
      "policy" => "own"
    }

    {:ok, agent} = WardrikDaemon.CreateAgent.create(daemon, context.admin, {"acme", input})
    trigger = %{"trigger" => "daily", "every" => "1d", "prompt" => "Check."}

    Wardrik.Testing.Model.answer(context.fake, [
      calling("call_1", "self_read", %{}),
      calling("call_2", "self_trigger_set", trigger),
      answer("Done.")
    ])

    {:ok, _reply} = Wardrik.Agent.reply(context.admin, agent.id, "Set a daily check.")

    {:ok, %{"items" => items}} =
      Wardrik.run(context.admin, "agent.timeline", %{"agent" => agent.id})

    steps =
      for %{"kind" => "run", "steps" => steps} <- items,
          %{"type" => "tool"} = step <- steps,
          do: step

    assert [
             %{"name" => "self_read", "status" => "ok"},
             %{"name" => "self_trigger_set", "status" => "ok"}
           ] =
             Enum.map(steps, &Map.take(&1, ["name", "status"]))

    {:ok, definition} = Wardrik.run(context.admin, "agent.definition", %{"agent" => agent.id})
    assert [%{"name" => "daily"}] = definition["definition"]["triggers"]
  end
end

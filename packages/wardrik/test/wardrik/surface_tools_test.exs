defmodule Wardrik.SurfaceToolsTest do
  use ExUnit.Case, async: true

  import Wardrik.Test.LLM
  import Wardrik.Test.Wardrik

  setup :start_wardrik

  setup %{wardrik: wardrik} do
    :ok =
      wardrik
      |> Wardrik.events()
      |> Wardrik.EventLog.subscribe(:all)

    scope = owner(wardrik)

    run!(scope, "agent.define", %{
      "agent" => "acme/clerk",
      "model" => "anthropic:claude-haiku-4-5",
      "instructions" => "Help with orders."
    })

    %{scope: scope}
  end

  @catalog "https://wardrik.tech/a2ui/v1/catalog.json"

  @order [
    %{"version" => "1.0", "createSurface" => %{"surfaceId" => "order", "catalogId" => @catalog}},
    %{
      "version" => "1.0",
      "updateComponents" => %{
        "surfaceId" => "order",
        "components" => [%{"id" => "root", "component" => "Text", "text" => "Order A-1042"}]
      }
    }
  ]

  defp script(fake, answers) do
    {:ok, steps} = Agent.start_link(fn -> answers end)
    test = self()

    Wardrik.Testing.Model.answer(fake, fn request ->
      send(test, {:request, request})
      Agent.get_and_update(steps, fn [next | rest] -> {next, rest} end)
    end)
  end

  defp ask(scope, input), do: run!(scope, "agent.ask", Map.put(input, "agent", "acme/clerk"))

  defp read_timeline(scope),
    do: run!(scope, "agent.timeline", %{"agent" => "acme/clerk"})["items"]

  defp list_tool_names(%{"tools" => tools}),
    do: Enum.map(tools, &(&1["name"] || &1["function"]["name"]))

  defp read_last_text(request) do
    %{content: content} =
      request
      |> Wardrik.Testing.Model.messages()
      |> List.last()

    Enum.map_join(content, &to_string(Map.get(&1, :text, "")))
  end

  test "an agent shows a surface, which waits in the group ui until opened", %{
    fake: fake,
    scope: scope
  } do
    script(fake, [calling([call("c1", "show", %{"messages" => @order})]), answer("Shown.")])
    ask(scope, %{"content" => "Show me the order."})
    until("wardrik.run.completed")

    assert_received {:request, first}
    names = list_tool_names(first)
    assert "tools_open" in names
    refute "show" in names

    assert [_asked, %{"steps" => [tool | _rest]}] = read_timeline(scope)

    assert %{
             "name" => "show",
             "status" => "ok",
             "arguments" => %{"messages" => @order},
             "result" => %{"surfaces" => ["order"], "note" => note}
           } = tool

    assert note =~ "chat app"
  end

  test "a refused message goes back to the model with the reason", %{fake: fake, scope: scope} do
    broken =
      put_in(@order, [Access.at(1), "updateComponents", "components"], [
        %{"id" => "root", "component" => "Text"}
      ])

    script(fake, [calling([call("c1", "show", %{"messages" => broken})]), answer("Fixing it.")])
    ask(scope, %{"content" => "Show me the order."})
    until("wardrik.run.completed")

    assert [_asked, %{"steps" => [%{"status" => "error", "error" => error} | _rest]}] =
             read_timeline(scope)

    assert error =~ "Message 1 was refused at /updateComponents/components/0"
    assert error =~ "'text' is required"
  end

  test "a click reaches the agent as the action, and shows as what the person did", %{
    fake: fake,
    scope: scope
  } do
    script(fake, [answer("Approved."), answer("Done.")])

    action = %{
      "name" => "approve",
      "surfaceId" => "order",
      "sourceComponentId" => "approveButton",
      "timestamp" => "2026-12-20T21:40:00Z",
      "context" => %{"order" => "A-1042"}
    }

    ask(scope, %{
      "action" => Map.put(action, "userMessage", "Approve order A-1042"),
      "data_model" => %{"note" => "Rush"}
    })

    created = until("wardrik.message.created")
    assert %{"action" => %{"name" => "approve"}} = created["data"]
    until("wardrik.run.completed")

    assert_received {:request, request}
    said = read_last_text(request)
    assert said =~ "The person clicked on the surface order"
    assert said =~ ~s("sourceComponentId":"approveButton")
    assert said =~ ~s({"note":"Rush"})

    ask(scope, %{"action" => action})
    until("wardrik.run.completed")

    assert [
             %{"kind" => "user", "text" => "Approve order A-1042"},
             _run,
             %{"kind" => "user", "text" => "Clicked approve"},
             _second
           ] = read_timeline(scope)
  end

  test "the input of a click names the action's fields", %{scope: scope} do
    assert {:error, %{type: :invalid_request}} =
             Wardrik.run(scope, "agent.ask", %{
               "agent" => "acme/clerk",
               "action" => %{"name" => "go"}
             })

    assert {:error, %{type: :invalid_request}} =
             Wardrik.run(scope, "agent.ask", %{
               "agent" => "acme/clerk",
               "content" => "Hi",
               "data_model" => %{}
             })
  end

  test "warns about an input whose value is fixed, and shows the surface anyway" do
    components = [
      %{"id" => "root", "component" => "Column", "children" => ["replicas", "region"]},
      %{
        "id" => "replicas",
        "component" => "Slider",
        "label" => "Replicas",
        "min" => 1,
        "max" => 5,
        "value" => 1
      },
      %{
        "id" => "region",
        "component" => "ChoicePicker",
        "label" => "Region",
        "options" => [%{"label" => "eu", "value" => "eu"}],
        "value" => %{"@path" => "/region"}
      }
    ]

    messages = [
      %{
        "version" => "1.0",
        "createSurface" => %{
          "surfaceId" => "deploy",
          "catalogId" => @catalog,
          "components" => components
        }
      }
    ]

    assert {:ok, %{"surfaces" => ["deploy"], "warning" => warning}} =
             Wardrik.SurfaceTools.check(messages)

    assert warning =~ "never comes back: replicas."
    assert {:ok, answer} = Wardrik.SurfaceTools.check(@order)
    refute Map.has_key?(answer, "warning")
  end
end

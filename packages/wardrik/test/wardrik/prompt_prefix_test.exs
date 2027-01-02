defmodule Wardrik.PromptPrefixTest do
  @moduledoc """
  Checks that each model call starts with everything the call before it sent. A provider's cache
  reads a prompt's tools, instructions and messages in that order, and stops at the first change.
  """
  use ExUnit.Case, async: true

  import Wardrik.Test.LLM
  import Wardrik.Test.Wardrik

  @agent "acme/triage"

  setup context do
    {fake, endpoints} = Wardrik.Test.Model.start()
    store_name = :"store #{context.test}"
    store = Wardrik.Test.Store.new(store_name)

    wardrik =
      Wardrik.new(
        authorizer: {Wardrik.Test.Allow, []},
        resolver: {Wardrik.Test.Owned, :"wardrik #{context.test}"},
        name: :"wardrik #{context.test}",
        store: store,
        idle_timeout: 1,
        endpoints: endpoints
      )

    start_supervised!({Wardrik.Store, store})
    start_supervised!({Wardrik, wardrik})

    :ok =
      wardrik
      |> Wardrik.events()
      |> Wardrik.EventLog.subscribe(:all)

    %{scope: owner(wardrik), fake: fake}
  end

  defp write(id, path, text),
    do: calling([call(id, "write_file", %{"path" => path, "content" => text})])

  defp ask(scope, text) do
    ask!(scope, %{"agent" => @agent, "content" => text})
    until("wardrik.run.completed")
  end

  defp collect_requests(requests \\ []) do
    receive do
      {:request, request} -> collect_requests([request | requests])
    after
      0 -> Enum.reverse(requests)
    end
  end

  test "stays the same when the agent writes its memory, adds a file, and writes its digest",
       %{scope: scope, fake: fake} do
    test = self()

    {:ok, queue} =
      Agent.start_link(fn ->
        [
          write("call_1", "MEMORY.md", "Likes tea."),
          answer("Noted."),
          write("call_2", "notes.md", "Tea at four."),
          answer("Written."),
          answer("Tea."),
          answer("Asked about tea.")
        ]
      end)

    Wardrik.Testing.Model.answer(fake, fn request ->
      send(test, {:request, request})
      Agent.get_and_update(queue, fn [next | rest] -> {next, rest} end)
    end)

    run!(scope, "agent.define", %{
      "agent" => @agent,
      "model" => "anthropic:claude-haiku-4-5",
      "instructions" => "Be brief.",
      "tools" => ["files"],
      "context" => ["MEMORY.md"]
    })

    for text <- ["I like tea.", "Write down when.", "What do I like?"], do: ask(scope, text)
    until("wardrik.agent.stopped")

    requests = collect_requests()
    assert [_, _, _, _, _, _] = requests

    for [earlier, later] <- Enum.chunk_every(requests, 2, 1, :discard) do
      assert later["tools"] == earlier["tools"]
      assert List.starts_with?(later["messages"], earlier["messages"])
    end
  end
end

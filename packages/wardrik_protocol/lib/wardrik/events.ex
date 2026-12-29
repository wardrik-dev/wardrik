defmodule Wardrik.Events do
  @moduledoc """
  Reads and follows what several agents did, in one list. Use it for a page that shows the activity of a
  team's agents.

  Each entry is a `Wardrik.Event`, such as a run that started or a tool that was called.
  [Events](https://hexdocs.pm/wardrik/events.html) introduces them. For one agent, use `Wardrik.Agent.events/2`.

      {:ok, cursor} = Wardrik.Events.head(scope, agents: ["agt_1"])
      {:ok, stream} = Wardrik.Events.stream_list(scope, agents: ["agt_1"], after: cursor)
  """

  use Wardrik.Operations.Functions, prefix: "events"
end

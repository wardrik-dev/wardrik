defmodule Wardrik.Authorizer.AllowAll do
  @moduledoc """
  An authorizer that allows every operation. Use it to try Wardrik, or in tests.

  `Wardrik.Authorizer` shows how to write your own, and [Connect agents to your
  users](users-and-agents.md) shows when to.

      Wardrik.start_link(
        name: MyApp.AgentRuntime,
        authorizer: {Wardrik.Authorizer.AllowAll, []},
        resolver: {Wardrik.Resolver.Nobody, []}
      )

  Any user can read, change and delete any agent, and approve its tool calls. Before users of your
  app can reach agents, write a `Wardrik.Authorizer` that checks what each user may do.

  An agent's policy still applies. A call that the policy asks about still waits for a person, but
  any user may approve it.
  """

  @behaviour Wardrik.Authorizer

  @impl true
  def authorize(_request, _opts), do: :ok
end

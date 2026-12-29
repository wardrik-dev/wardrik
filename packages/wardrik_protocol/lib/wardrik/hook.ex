defmodule Wardrik.Hook do
  @moduledoc """
  Delivers a service's request to an agent's webhook trigger.

  A trigger asks an agent without anyone typing, and a webhook is one kind: a service sends a
  request. [Triggers](https://hexdocs.pm/wardrik/triggers.html) introduces them.

      :ok = Wardrik.Hook.deliver(scope,
        agent: "agt_1",
        trigger: "issues",
        body: body,
        headers: headers
      )
  """

  use Wardrik.Operations.Functions, prefix: "hook"
end

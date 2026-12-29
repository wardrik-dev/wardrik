defmodule Wardrik.Hook do
  @moduledoc """
  Passes a webhook from another service, such as GitHub or Stripe, to an agent, which then works
  on what the webhook says.

  Your app may already have a controller that receives webhooks. Call `deliver/2` from it, with
  the request's body and headers unchanged. The agent needs a trigger of the kind webhook, which
  says how to check the request's signature and what to ask the agent.
  [Triggers](https://hexdocs.pm/wardrik/triggers.html) adds one.

      :ok = Wardrik.Hook.deliver(scope,
        agent: "agt_1",
        trigger: "issues",
        body: body,
        headers: headers
      )
  """

  use Wardrik.Operations.Functions, prefix: "hook"
end

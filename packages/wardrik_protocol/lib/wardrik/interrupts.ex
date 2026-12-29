defmodule Wardrik.Interrupts do
  @moduledoc """
  Lists the calls that wait for a person, across every agent that the user can see. Use it for a page
  such as "Waiting for your approval".

  A call waits when a rule asks for an approval, such as before a refund, or when a user must sign in to
  a service first. Approve or deny one with `Wardrik.Agent.approve/2` or `Wardrik.Agent.deny/2`.
  [Approvals](https://hexdocs.pm/wardrik/approvals.html) shows the whole path.

      Wardrik.Interrupts.list(scope)
      #=> {:ok, [%Wardrik.Interrupt{id: "call_1", agent: "agt_1", reason: :tool_approval, ...}]}
  """

  use Wardrik.Operations.Functions, prefix: "interrupts"
end

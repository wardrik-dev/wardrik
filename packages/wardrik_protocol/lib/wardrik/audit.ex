defmodule Wardrik.Audit do
  @moduledoc """
  Reads the audit log, which records who changed what, and when. Use it to answer a question such
  as "Who changed this agent's instructions?"

  Wardrik adds an entry for each change that a person or an agent makes, such as defining an
  agent. Your app doesn't write the entries itself.
  [Operations](https://hexdocs.pm/wardrik/operations.html) introduces the changes that the log
  records, and [Events](https://hexdocs.pm/wardrik/events.html) shows how to follow what agents
  do.

      Wardrik.Audit.list(scope, limit: 50)
      #=> {:ok, %Wardrik.Page{events: [%Wardrik.Event{type: "wardrik.agent.defined", ...}], next: 1}}
  """

  use Wardrik.Operations.Functions, prefix: "audit"
end

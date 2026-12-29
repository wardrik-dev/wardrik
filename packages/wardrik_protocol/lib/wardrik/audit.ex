defmodule Wardrik.Audit do
  @moduledoc """
  Operations on the deployment's audit log.

  The log records each change that a person or an agent made, such as defining an agent.
  [Operations](https://hexdocs.pm/wardrik/operations.html) introduces operations.

      Wardrik.Audit.list(scope, limit: 50)
      #=> {:ok, %Wardrik.Page{events: [%Wardrik.Event{type: "wardrik.agent.defined", ...}], next: 1}}
  """

  use Wardrik.Operations.Functions, prefix: "audit"
end

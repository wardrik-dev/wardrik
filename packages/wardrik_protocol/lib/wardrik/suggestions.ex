defmodule Wardrik.Suggestions do
  @moduledoc """
  Operations on the suggestions made to an owner: ways to help that an agent or a person
  suggests, which a person accepts or declines.

      Wardrik.Suggestions.list(scope, "acme/@jon")
      #=> {:ok, [%Wardrik.Suggestion{name: "file-invoices", status: :open, ...}]}

      Wardrik.Suggestions.accept(scope, owner: "acme/@jon", name: "file-invoices")
      #=> {:ok, %Wardrik.Suggestion{status: :accepted, ...}}

  A suggestion has a title, a reason with the evidence, and steps. Each step is an operation and
  its input, such as `workflows.put` with a workflow. Every agent with a principal can make
  suggestions to its principal with the tool `suggest`.

  Accepting a suggestion runs its steps in order as whoever accepts it. In a step's input, the
  owner `"me"` is the suggestion's owner. Each step is authorized
  first, and no step runs unless that person may run every step. Declining a suggestion keeps the
  person's note, and no one can make a suggestion with the same name again. Each agent may have as
  many open suggestions as Wardrik's `:open_suggestions` option allows.

  Making a suggestion is `suggestion.put`, reading suggestions is `suggestion.read`, and accepting
  or declining one is `suggestion.decide`, each on `{:suggestion, owner}`. Your authorizer decides
  them. An agent's tool `suggest` makes a suggestion for the agent's principal without asking your
  authorizer.
  """

  use Wardrik.Operations.Functions, prefix: "suggestions"
end

defmodule Wardrik.Policies do
  @moduledoc """
  Operations on the policies an owner keeps, which their agents' definitions name.

      Wardrik.Policies.put(scope, owner: "acme", name: "coding", policy: %{"ask" => ["shell/*"]})
      #=> {:ok, %Wardrik.PolicyEntry{owner: "acme", name: "coding", source: :runtime, ...}}

  No owner can save a policy with the same name as a policy in Wardrik's `:policies` option. Your
  resolver gives each agent the saved policies it may use. Using another owner's policy is
  `policy.use` on `{:policy, owner}`, which your authorizer decides.
  """

  use Wardrik.Operations.Functions, prefix: "policies"
end

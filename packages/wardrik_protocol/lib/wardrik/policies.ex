defmodule Wardrik.Policies do
  @moduledoc """
  Operations on the policies an owner keeps, which their agents' definitions name.

      Wardrik.Policies.put(scope, "acme", "coding", policy: %{"ask" => ["shell/*"]})
      #=> {:ok, %Wardrik.PolicyEntry{owner: "acme", name: "coding", source: :runtime, ...}}

  The names of the policies the deployment starts with are taken for every owner. Your resolver
  gives each agent the policies it reaches. Reaching another owner's is `policy.use` on
  `{:policy, owner}`, as your authorizer decides.
  """

  use Wardrik.Operations.Functions, prefix: "policies"
end
